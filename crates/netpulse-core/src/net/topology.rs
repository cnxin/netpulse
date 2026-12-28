//! Native Network Topology Discovery Collector (SNMP LLDP-MIB / CDP-MIB & SSH/Telnet BFS).
//!
//! Security: All SNMP communities, USM passwords, and SSH/Telnet credentials exist strictly
//! in memory for the duration of the discovery call and are never persisted or echoed back.

use std::collections::{HashMap, HashSet, VecDeque};
use std::net::Ipv4Addr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Instant;

use regex::Regex;
use serde::{Deserialize, Serialize};

use super::batch_ops::{
    native_batch_cancel, native_batch_exec_stream, BatchExecRequest, BatchTargetInput,
};
use super::snmp::{native_snmp_get, native_snmp_walk, SnmpTargetConfig, SnmpVarBind};
use super::validate_host;

static TOPO_CANCEL: AtomicBool = AtomicBool::new(false);

// =============================================================================
// Public Models
// =============================================================================

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TopologySnmpRequest {
    pub seed_hosts: Vec<String>,
    pub port: Option<u16>,
    pub version: Option<String>,
    pub community: Option<String>,
    pub v3_username: Option<String>,
    pub v3_sec_level: Option<String>,
    pub v3_auth_proto: Option<String>,
    pub v3_auth_password: Option<String>,
    pub v3_priv_proto: Option<String>,
    pub v3_priv_password: Option<String>,
    pub v3_context_name: Option<String>,
    pub timeout_ms: Option<u64>,
    pub max_hops: Option<u8>,
    pub max_devices: Option<usize>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TopologySshRequest {
    pub seed_hosts: Vec<String>,
    /// `"ssh"` | `"telnet"`
    pub protocol: Option<String>,
    pub port: Option<u16>,
    /// `"auto"` | `"h3c"` | `"huawei"` | `"cisco"` | `"ruijie"` | `"juniper"` | `"linux"`
    pub vendor: Option<String>,
    pub username: Option<String>,
    pub password: Option<String>,
    pub private_key_pem: Option<String>,
    pub key_passphrase: Option<String>,
    pub jump_host: Option<String>,
    pub jump_port: Option<u16>,
    pub jump_username: Option<String>,
    pub jump_password: Option<String>,
    pub connect_timeout_ms: Option<u64>,
    pub command_timeout_ms: Option<u64>,
    pub max_hops: Option<u8>,
    pub max_devices: Option<usize>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscoveredNeighbor {
    pub local_device: String,
    pub local_ip: Option<String>,
    pub local_port: String,
    pub remote_device: String,
    pub remote_port: String,
    pub remote_ip: Option<String>,
    pub remote_platform: Option<String>,
    pub remote_chassis_id: Option<String>,
    pub protocol: String,
    pub vendor: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscoveredDevice {
    pub host: String,
    pub resolved_ip: Option<String>,
    pub sys_name: String,
    pub sys_descr: Option<String>,
    pub vendor: String,
    pub depth: u8,
    pub ok: bool,
    pub error: Option<String>,
    pub neighbor_count: usize,
    pub raw_output: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TopologyDiscoveryResult {
    pub mode: String,
    pub devices: Vec<DiscoveredDevice>,
    pub neighbors: Vec<DiscoveredNeighbor>,
    pub cancelled: bool,
    pub elapsed_ms: u64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase", tag = "event", content = "data")]
pub enum TopologyProgressEvent {
    #[serde(rename_all = "camelCase")]
    Started {
        mode: String,
        seed_count: usize,
        max_hops: u8,
        max_devices: usize,
    },
    #[serde(rename_all = "camelCase")]
    DeviceProbing {
        host: String,
        depth: u8,
        scanned: usize,
    },
    #[serde(rename_all = "camelCase")]
    DeviceDone {
        device: DiscoveredDevice,
        neighbors: Vec<DiscoveredNeighbor>,
    },
    #[serde(rename_all = "camelCase")]
    Finished { result: TopologyDiscoveryResult },
}

pub fn native_topology_cancel() {
    TOPO_CANCEL.store(true, Ordering::SeqCst);
    native_batch_cancel();
}

// =============================================================================
// OID & Vendor Helpers
// =============================================================================

pub fn infer_vendor_from_sys(sys_object_id: Option<&str>, sys_descr: Option<&str>) -> String {
    let oid = sys_object_id.unwrap_or("");
    let descr = sys_descr.unwrap_or("");
    if oid.starts_with("1.3.6.1.4.1.25506") || descr.to_ascii_lowercase().contains("h3c") || descr.to_ascii_lowercase().contains("comware") {
        return "h3c".to_string();
    }
    if oid.starts_with("1.3.6.1.4.1.2011") || descr.to_ascii_lowercase().contains("huawei") || descr.to_ascii_lowercase().contains("vrp") {
        return "huawei".to_string();
    }
    if oid.starts_with("1.3.6.1.4.1.4881") || descr.to_ascii_lowercase().contains("ruijie") || descr.to_ascii_lowercase().contains("rgos") {
        return "ruijie".to_string();
    }
    if oid.starts_with("1.3.6.1.4.1.9") || descr.to_ascii_lowercase().contains("cisco") || descr.to_ascii_lowercase().contains("nx-os") {
        return "cisco".to_string();
    }
    if oid.starts_with("1.3.6.1.4.1.2636") || descr.to_ascii_lowercase().contains("juniper") || descr.to_ascii_lowercase().contains("junos") {
        return "juniper".to_string();
    }
    if descr.to_ascii_lowercase().contains("linux") {
        return "linux".to_string();
    }
    "unknown".to_string()
}

fn is_crawlable_ipv4(raw: &str) -> bool {
    let Ok(ip) = raw.trim().parse::<Ipv4Addr>() else {
        return false;
    };
    !ip.is_unspecified() && !ip.is_loopback() && !ip.is_broadcast() && !ip.is_multicast()
}

pub fn decode_cdp_ipv4(value: &str) -> Option<String> {
    let s = value.trim();
    if is_crawlable_ipv4(s) {
        return Some(s.to_string());
    }
    let hex_parts: Vec<&str> = s.split(':').collect();
    if hex_parts.len() == 4 {
        let mut octs = [0u8; 4];
        let mut ok = true;
        for (i, p) in hex_parts.iter().enumerate() {
            if let Ok(v) = u8::from_str_radix(p.trim(), 16) {
                octs[i] = v;
            } else {
                ok = false;
                break;
            }
        }
        if ok {
            let ip = Ipv4Addr::from(octs).to_string();
            if is_crawlable_ipv4(&ip) {
                return Some(ip);
            }
        }
    }
    let bytes = s.as_bytes();
    if bytes.len() == 4 {
        let ip = Ipv4Addr::new(bytes[0], bytes[1], bytes[2], bytes[3]).to_string();
        if is_crawlable_ipv4(&ip) {
            return Some(ip);
        }
    }
    None
}

fn oid_tail_numbers(oid: &str, prefix: &str) -> Option<Vec<u32>> {
    let rest = oid.strip_prefix(prefix)?.strip_prefix('.')?;
    let mut nums = Vec::new();
    for seg in rest.split('.') {
        nums.push(seg.parse::<u32>().ok()?);
    }
    Some(nums)
}

#[derive(Default)]
struct LldpRemAccum {
    chassis_id: String,
    port_id: String,
    port_desc: String,
    sys_name: String,
    sys_desc: String,
    mgmt_ip: Option<String>,
}

#[derive(Default)]
struct CdpRemAccum {
    device_id: String,
    port_id: String,
    platform: String,
    mgmt_ip: Option<String>,
}

/// Parses raw SNMP walk varbinds from LLDP-MIB and CDP-MIB into structured neighbors.
#[allow(clippy::too_many_arguments)]
pub fn parse_snmp_neighbors(
    local_device: &str,
    local_ip: Option<&str>,
    vendor: &str,
    loc_port_binds: &[SnmpVarBind],
    if_name_binds: &[SnmpVarBind],
    lldp_rem_binds: &[SnmpVarBind],
    lldp_man_binds: &[SnmpVarBind],
    cdp_binds: &[SnmpVarBind],
) -> Vec<DiscoveredNeighbor> {
    // 1. Local LLDP port map: locPortNum -> portName
    let mut lldp_loc_id: HashMap<u32, String> = HashMap::new();
    let mut lldp_loc_desc: HashMap<u32, String> = HashMap::new();
    for vb in loc_port_binds {
        if let Some(tail) = oid_tail_numbers(&vb.oid, "1.0.8802.1.1.2.1.3.7.1.3") {
            if let Some(&port_num) = tail.first() {
                if !vb.value.trim().is_empty() {
                    lldp_loc_id.insert(port_num, vb.value.trim().to_string());
                }
            }
        } else if let Some(tail) = oid_tail_numbers(&vb.oid, "1.0.8802.1.1.2.1.3.7.1.4") {
            if let Some(&port_num) = tail.first() {
                if !vb.value.trim().is_empty() {
                    lldp_loc_desc.insert(port_num, vb.value.trim().to_string());
                }
            }
        }
    }

    // 2. ifName / ifDescr map: ifIndex -> name
    let mut if_names: HashMap<u32, String> = HashMap::new();
    for vb in if_name_binds {
        let idx_opt = oid_tail_numbers(&vb.oid, "1.3.6.1.2.1.31.1.1.1.1")
            .or_else(|| oid_tail_numbers(&vb.oid, "1.3.6.1.2.1.2.2.1.2"))
            .and_then(|v| v.first().copied());
        if let Some(idx) = idx_opt {
            if !vb.value.trim().is_empty() {
                if_names.entry(idx).or_insert_with(|| vb.value.trim().to_string());
            }
        }
    }

    // 3. LLDP remote table: 1.0.8802.1.1.2.1.4.1.1.<col>.<timeMark>.<locPortNum>.<remIndex>
    let mut lldp_map: HashMap<(u32, u32, u32), LldpRemAccum> = HashMap::new();
    for vb in lldp_rem_binds {
        let Some(tail) = oid_tail_numbers(&vb.oid, "1.0.8802.1.1.2.1.4.1.1") else {
            continue;
        };
        if tail.len() < 4 {
            continue;
        }
        let col = tail[0];
        let key = (tail[1], tail[2], tail[3]);
        let val = vb.value.trim().to_string();
        let entry = lldp_map.entry(key).or_default();
        match col {
            5 => entry.chassis_id = val,
            7 => entry.port_id = val,
            8 => entry.port_desc = val,
            9 => entry.sys_name = val,
            10 => entry.sys_desc = val,
            _ => {}
        }
    }

    // 4. LLDP remote management address table:
    // 1.0.8802.1.1.2.1.4.2.1.<col>.<timeMark>.<locPortNum>.<remIndex>.<addrSubtype>.<addrLen>.<a1>.<a2>.<a3>.<a4>
    for vb in lldp_man_binds {
        let Some(tail) = oid_tail_numbers(&vb.oid, "1.0.8802.1.1.2.1.4.2.1") else {
            continue;
        };
        if tail.len() >= 10 && tail[4] == 1 && tail[5] == 4 {
            let key = (tail[1], tail[2], tail[3]);
            let ip = format!("{}.{}.{}.{}", tail[6], tail[7], tail[8], tail[9]);
            if is_crawlable_ipv4(&ip) {
                if let Some(entry) = lldp_map.get_mut(&key) {
                    if entry.mgmt_ip.is_none() {
                        entry.mgmt_ip = Some(ip);
                    }
                }
            }
        }
    }

    let mut out = Vec::new();
    let mut seen_keys: HashSet<String> = HashSet::new();

    for ((_, loc_port_num, _), acc) in lldp_map {
        let remote_device = if !acc.sys_name.is_empty() {
            acc.sys_name.clone()
        } else if let Some(ref ip) = acc.mgmt_ip {
            ip.clone()
        } else if !acc.chassis_id.is_empty() {
            acc.chassis_id.clone()
        } else {
            continue;
        };
        let local_port = lldp_loc_id
            .get(&loc_port_num)
            .filter(|s| !s.contains(':') || s.contains('/'))
            .or_else(|| lldp_loc_desc.get(&loc_port_num))
            .or_else(|| if_names.get(&loc_port_num))
            .cloned()
            .unwrap_or_else(|| format!("Port-{loc_port_num}"));
        let remote_port = if !acc.port_id.is_empty() && (!acc.port_id.contains(':') || acc.port_id.contains('/')) {
            acc.port_id.clone()
        } else if !acc.port_desc.is_empty() {
            acc.port_desc.clone()
        } else if !acc.port_id.is_empty() {
            acc.port_id.clone()
        } else {
            "—".to_string()
        };

        let dedup = format!(
            "{}|{}|{}",
            local_port.to_ascii_lowercase(),
            remote_device.to_ascii_lowercase(),
            remote_port.to_ascii_lowercase()
        );
        if seen_keys.insert(dedup) {
            out.push(DiscoveredNeighbor {
                local_device: local_device.to_string(),
                local_ip: local_ip.map(str::to_string),
                local_port,
                remote_device,
                remote_port,
                remote_ip: acc.mgmt_ip,
                remote_platform: if acc.sys_desc.is_empty() {
                    None
                } else {
                    Some(acc.sys_desc.chars().take(120).collect())
                },
                remote_chassis_id: if acc.chassis_id.is_empty() {
                    None
                } else {
                    Some(acc.chassis_id)
                },
                protocol: "SNMP-LLDP".to_string(),
                vendor: vendor.to_string(),
            });
        }
    }

    // 5. CDP cache table: 1.3.6.1.4.1.9.9.23.1.2.1.1.<col>.<ifIndex>.<devIndex>
    let mut cdp_map: HashMap<(u32, u32), CdpRemAccum> = HashMap::new();
    for vb in cdp_binds {
        let Some(tail) = oid_tail_numbers(&vb.oid, "1.3.6.1.4.1.9.9.23.1.2.1.1") else {
            continue;
        };
        if tail.len() < 3 {
            continue;
        }
        let col = tail[0];
        let key = (tail[1], tail[2]);
        let val = vb.value.trim().to_string();
        let entry = cdp_map.entry(key).or_default();
        match col {
            4 => {
                if let Some(ip) = decode_cdp_ipv4(&val) {
                    entry.mgmt_ip = Some(ip);
                }
            }
            6 => entry.device_id = val,
            7 => entry.port_id = val,
            8 => entry.platform = val,
            _ => {}
        }
    }

    for ((if_index, _), acc) in cdp_map {
        if acc.device_id.is_empty() {
            continue;
        }
        let local_port = if_names
            .get(&if_index)
            .cloned()
            .unwrap_or_else(|| format!("ifIndex-{if_index}"));
        let remote_port = if acc.port_id.is_empty() {
            "—".to_string()
        } else {
            acc.port_id
        };
        let dedup = format!(
            "{}|{}|{}",
            local_port.to_ascii_lowercase(),
            acc.device_id.to_ascii_lowercase(),
            remote_port.to_ascii_lowercase()
        );
        if seen_keys.insert(dedup) {
            out.push(DiscoveredNeighbor {
                local_device: local_device.to_string(),
                local_ip: local_ip.map(str::to_string),
                local_port,
                remote_device: acc.device_id,
                remote_port,
                remote_ip: acc.mgmt_ip,
                remote_platform: if acc.platform.is_empty() {
                    None
                } else {
                    Some(acc.platform.chars().take(120).collect())
                },
                remote_chassis_id: None,
                protocol: "SNMP-CDP".to_string(),
                vendor: vendor.to_string(),
            });
        }
    }

    out
}

// =============================================================================
// Native SNMP Multi-Hop Topology Discovery
// =============================================================================

pub async fn native_topology_discover_snmp<F>(
    req: TopologySnmpRequest,
    on_event: F,
) -> Result<TopologyDiscoveryResult, String>
where
    F: Fn(TopologyProgressEvent) + Send + Sync + 'static,
{
    TOPO_CANCEL.store(false, Ordering::SeqCst);
    let started = Instant::now();
    let max_hops = req.max_hops.unwrap_or(1).clamp(1, 3);
    let max_devices = req.max_devices.unwrap_or(24).clamp(1, 60);

    let mut queue: VecDeque<(String, u8)> = VecDeque::new();
    let mut queued: HashSet<String> = HashSet::new();
    for raw in &req.seed_hosts {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            continue;
        }
        let valid = validate_host(trimmed)?;
        if queued.insert(valid.to_ascii_lowercase()) {
            queue.push_back((valid, 0));
        }
    }
    if queue.is_empty() {
        return Err("请至少输入 1 个种子设备 IP 或主机名".to_string());
    }

    on_event(TopologyProgressEvent::Started {
        mode: "snmp".to_string(),
        seed_count: queue.len(),
        max_hops,
        max_devices,
    });

    let mut devices = Vec::new();
    let mut all_neighbors = Vec::new();

    while let Some((host, depth)) = queue.pop_front() {
        if TOPO_CANCEL.load(Ordering::SeqCst) || devices.len() >= max_devices {
            break;
        }
        on_event(TopologyProgressEvent::DeviceProbing {
            host: host.clone(),
            depth,
            scanned: devices.len(),
        });

        let cfg = SnmpTargetConfig {
            host: host.clone(),
            port: req.port,
            version: req.version.clone(),
            community: req.community.clone(),
            v3_username: req.v3_username.clone(),
            v3_sec_level: req.v3_sec_level.clone(),
            v3_auth_proto: req.v3_auth_proto.clone(),
            v3_auth_password: req.v3_auth_password.clone(),
            v3_priv_proto: req.v3_priv_proto.clone(),
            v3_priv_password: req.v3_priv_password.clone(),
            v3_context_name: req.v3_context_name.clone(),
            timeout_ms: Some(req.timeout_ms.unwrap_or(3500).clamp(1000, 15_000)),
        };

        let sys_res = native_snmp_get(
            cfg.clone(),
            vec![
                "1.3.6.1.2.1.1.5.0".to_string(),
                "1.3.6.1.2.1.1.1.0".to_string(),
                "1.3.6.1.2.1.1.2.0".to_string(),
            ],
        )
        .await;

        let Ok(sys_q) = sys_res else {
            let err_msg = sys_res.err().unwrap_or_else(|| "SNMP 探测失败".to_string());
            let dev = DiscoveredDevice {
                host: host.clone(),
                resolved_ip: None,
                sys_name: host.clone(),
                sys_descr: None,
                vendor: "unknown".to_string(),
                depth,
                ok: false,
                error: Some(err_msg),
                neighbor_count: 0,
                raw_output: None,
            };
            on_event(TopologyProgressEvent::DeviceDone {
                device: dev.clone(),
                neighbors: Vec::new(),
            });
            devices.push(dev);
            continue;
        };

        let resolved_ip = sys_q.resolved_ip.clone();
        queued.insert(resolved_ip.to_ascii_lowercase());

        let mut sys_name = String::new();
        let mut sys_descr = None;
        let mut sys_obj_id = None;
        for vb in &sys_q.var_binds {
            if vb.oid == "1.3.6.1.2.1.1.5.0" && !vb.value.trim().is_empty() {
                sys_name = vb.value.trim().to_string();
            } else if vb.oid == "1.3.6.1.2.1.1.1.0" && !vb.value.trim().is_empty() {
                sys_descr = Some(vb.value.trim().to_string());
            } else if vb.oid == "1.3.6.1.2.1.1.2.0" && !vb.value.trim().is_empty() {
                sys_obj_id = Some(vb.value.trim().to_string());
            }
        }
        if sys_name.is_empty() {
            sys_name = host.clone();
        }
        let vendor = infer_vendor_from_sys(sys_obj_id.as_deref(), sys_descr.as_deref());

        // Walk LLDP local ports, ifName, LLDP remote table, LLDP mgmt table, and CDP cache
        let loc_ports = native_snmp_walk(cfg.clone(), "1.0.8802.1.1.2.1.3.7.1".to_string(), Some(260))
            .await
            .map(|r| r.var_binds)
            .unwrap_or_default();
        let if_names = native_snmp_walk(cfg.clone(), "1.3.6.1.2.1.31.1.1.1.1".to_string(), Some(260))
            .await
            .map(|r| r.var_binds)
            .unwrap_or_default();
        let lldp_rem = native_snmp_walk(cfg.clone(), "1.0.8802.1.1.2.1.4.1.1".to_string(), Some(500))
            .await
            .map(|r| r.var_binds)
            .unwrap_or_default();
        let lldp_man = native_snmp_walk(cfg.clone(), "1.0.8802.1.1.2.1.4.2.1".to_string(), Some(260))
            .await
            .map(|r| r.var_binds)
            .unwrap_or_default();
        let cdp_cache = native_snmp_walk(cfg.clone(), "1.3.6.1.4.1.9.9.23.1.2.1.1".to_string(), Some(400))
            .await
            .map(|r| r.var_binds)
            .unwrap_or_default();

        let dev_neighbors = parse_snmp_neighbors(
            &sys_name,
            Some(&resolved_ip),
            &vendor,
            &loc_ports,
            &if_names,
            &lldp_rem,
            &lldp_man,
            &cdp_cache,
        );

        if depth + 1 < max_hops {
            for nb in &dev_neighbors {
                if let Some(ref next_ip) = nb.remote_ip {
                    if is_crawlable_ipv4(next_ip)
                        && queued.len() < max_devices
                        && queued.insert(next_ip.to_ascii_lowercase())
                    {
                        queue.push_back((next_ip.clone(), depth + 1));
                    }
                }
            }
        }

        let dev = DiscoveredDevice {
            host: host.clone(),
            resolved_ip: Some(resolved_ip),
            sys_name,
            sys_descr,
            vendor,
            depth,
            ok: true,
            error: None,
            neighbor_count: dev_neighbors.len(),
            raw_output: None,
        };
        on_event(TopologyProgressEvent::DeviceDone {
            device: dev.clone(),
            neighbors: dev_neighbors.clone(),
        });
        devices.push(dev);
        all_neighbors.extend(dev_neighbors);
    }

    let result = TopologyDiscoveryResult {
        mode: "snmp".to_string(),
        devices,
        neighbors: all_neighbors,
        cancelled: TOPO_CANCEL.load(Ordering::SeqCst),
        elapsed_ms: started.elapsed().as_millis() as u64,
    };
    on_event(TopologyProgressEvent::Finished {
        result: result.clone(),
    });
    Ok(result)
}

// =============================================================================
// Native SSH / Telnet Multi-Hop Topology Discovery
// =============================================================================

fn ssh_commands_for_vendor(vendor: &str) -> Vec<String> {
    match vendor.trim().to_ascii_lowercase().as_str() {
        "h3c" | "comware" => vec![
            "display lldp neighbor-information verbose".to_string(),
            "display lldp neighbor-information list".to_string(),
        ],
        "huawei" | "vrp" => vec![
            "display lldp neighbor brief".to_string(),
            "display lldp neighbor".to_string(),
        ],
        "cisco" | "ios" | "nxos" => vec![
            "show cdp neighbors detail".to_string(),
            "show lldp neighbors detail".to_string(),
        ],
        "ruijie" => vec![
            "show lldp neighbors detail".to_string(),
            "show lldp neighbors".to_string(),
        ],
        "juniper" | "junos" => vec!["show lldp neighbors".to_string()],
        "linux" => vec!["lldpctl".to_string()],
        _ => vec![
            "display lldp neighbor-information list".to_string(),
            "display lldp neighbor brief".to_string(),
            "show cdp neighbors detail".to_string(),
            "show lldp neighbors detail".to_string(),
        ],
    }
}

fn extract_mgmt_ips_from_cli(raw: &str) -> Vec<String> {
    let re = Regex::new(
        r"(?i)(?:Management\s+address(?:\s+value)?|IP(?:v4)?\s+address|MgmtIP|\bIP)\s*:\s*(\d{1,3}(?:\.\d{1,3}){3})",
    )
    .ok();
    let Some(re) = re else {
        return Vec::new();
    };
    let mut ips = Vec::new();
    for cap in re.captures_iter(raw) {
        if let Some(m) = cap.get(1) {
            let ip = m.as_str().to_string();
            if is_crawlable_ipv4(&ip) && !ips.contains(&ip) {
                ips.push(ip);
            }
        }
    }
    ips
}

pub async fn native_topology_discover_ssh<F>(
    req: TopologySshRequest,
    on_event: F,
) -> Result<TopologyDiscoveryResult, String>
where
    F: Fn(TopologyProgressEvent) + Send + Sync + 'static,
{
    TOPO_CANCEL.store(false, Ordering::SeqCst);
    let started = Instant::now();
    let max_hops = req.max_hops.unwrap_or(1).clamp(1, 3);
    let max_devices = req.max_devices.unwrap_or(16).clamp(1, 40);
    let protocol = req
        .protocol
        .as_deref()
        .unwrap_or("ssh")
        .trim()
        .to_ascii_lowercase();
    let vendor = req.vendor.as_deref().unwrap_or("auto").trim().to_string();
    let commands = ssh_commands_for_vendor(&vendor);

    let mut frontier: Vec<String> = Vec::new();
    let mut visited: HashSet<String> = HashSet::new();
    for raw in &req.seed_hosts {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            continue;
        }
        let valid = validate_host(trimmed)?;
        if visited.insert(valid.to_ascii_lowercase()) {
            frontier.push(valid);
        }
    }
    if frontier.is_empty() {
        return Err("请至少输入 1 个种子设备 IP 或主机名".to_string());
    }

    on_event(TopologyProgressEvent::Started {
        mode: protocol.clone(),
        seed_count: frontier.len(),
        max_hops,
        max_devices,
    });

    let mut devices = Vec::new();

    for depth in 0..max_hops {
        if TOPO_CANCEL.load(Ordering::SeqCst) || frontier.is_empty() || devices.len() >= max_devices {
            break;
        }
        let remaining = max_devices.saturating_sub(devices.len());
        let batch_hosts: Vec<String> = frontier.drain(..).take(remaining).collect();
        for h in &batch_hosts {
            on_event(TopologyProgressEvent::DeviceProbing {
                host: h.clone(),
                depth,
                scanned: devices.len(),
            });
        }

        let targets: Vec<BatchTargetInput> = batch_hosts
            .iter()
            .enumerate()
            .map(|(idx, h)| BatchTargetInput {
                id: format!("topo-{depth}-{idx}"),
                name: h.clone(),
                host: h.clone(),
                port: req.port,
                protocol: Some(protocol.clone()),
                vendor: Some(vendor.clone()),
                username: req.username.clone(),
                password: req.password.clone(),
                private_key_pem: req.private_key_pem.clone(),
                key_passphrase: req.key_passphrase.clone(),
            })
            .collect();

        let batch_req = BatchExecRequest {
            targets,
            commands: commands.clone(),
            default_username: req.username.clone(),
            default_password: req.password.clone(),
            default_private_key_pem: req.private_key_pem.clone(),
            default_key_passphrase: req.key_passphrase.clone(),
            jump_host: req.jump_host.clone(),
            jump_port: req.jump_port,
            jump_username: req.jump_username.clone(),
            jump_password: req.jump_password.clone(),
            jump_private_key_pem: None,
            jump_key_passphrase: None,
            concurrency: Some(4),
            connect_timeout_ms: Some(req.connect_timeout_ms.unwrap_or(10_000)),
            command_timeout_ms: Some(req.command_timeout_ms.unwrap_or(12_000)),
            disable_paging: Some(true),
        };

        let summary = native_batch_exec_stream(batch_req, |_| {}).await?;
        let mut next_frontier = Vec::new();

        for host_res in summary.results {
            let combined_raw = host_res
                .commands
                .iter()
                .map(|c| format!("$ {}\n{}", c.command, c.output))
                .collect::<Vec<_>>()
                .join("\n\n");

            if host_res.ok && depth + 1 < max_hops {
                for next_ip in extract_mgmt_ips_from_cli(&combined_raw) {
                    if visited.len() < max_devices && visited.insert(next_ip.to_ascii_lowercase()) {
                        next_frontier.push(next_ip);
                    }
                }
            }

            let dev = DiscoveredDevice {
                host: host_res.host.clone(),
                resolved_ip: if is_crawlable_ipv4(&host_res.host) {
                    Some(host_res.host.clone())
                } else {
                    None
                },
                sys_name: host_res.name,
                sys_descr: None,
                vendor: host_res.vendor,
                depth,
                ok: host_res.ok,
                error: host_res.error,
                neighbor_count: 0,
                raw_output: if combined_raw.trim().is_empty() {
                    None
                } else {
                    Some(combined_raw)
                },
            };
            on_event(TopologyProgressEvent::DeviceDone {
                device: dev.clone(),
                neighbors: Vec::new(),
            });
            devices.push(dev);
        }

        frontier = next_frontier;
    }

    let result = TopologyDiscoveryResult {
        mode: protocol,
        devices,
        neighbors: Vec::new(),
        cancelled: TOPO_CANCEL.load(Ordering::SeqCst),
        elapsed_ms: started.elapsed().as_millis() as u64,
    };
    on_event(TopologyProgressEvent::Finished {
        result: result.clone(),
    });
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn vb(oid: &str, value: &str) -> SnmpVarBind {
        SnmpVarBind {
            oid: oid.to_string(),
            value_type: "OctetString".to_string(),
            value: value.to_string(),
            raw_u64: None,
        }
    }

    #[test]
    fn parses_lldp_and_cdp_snmp_varbinds_with_mgmt_ip() {
        let loc_ports = vec![
            vb("1.0.8802.1.1.2.1.3.7.1.3.24", "GigabitEthernet1/0/24"),
            vb("1.0.8802.1.1.2.1.3.7.1.3.49", "Ten-GigabitEthernet1/0/49"),
        ];
        let if_names = vec![vb("1.3.6.1.2.1.31.1.1.1.1.101", "GigabitEthernet0/1")];
        let lldp_rem = vec![
            vb("1.0.8802.1.1.2.1.4.1.1.5.0.24.1", "38:91:D5:AA:11:00"),
            vb("1.0.8802.1.1.2.1.4.1.1.7.0.24.1", "GigabitEthernet0/0/1"),
            vb("1.0.8802.1.1.2.1.4.1.1.9.0.24.1", "SW-AGG-01"),
            vb("1.0.8802.1.1.2.1.4.1.1.10.0.24.1", "H3C Comware Platform Software"),
        ];
        let lldp_man = vec![vb("1.0.8802.1.1.2.1.4.2.1.4.0.24.1.1.4.10.10.1.1", "100")];
        let cdp = vec![
            vb("1.3.6.1.4.1.9.9.23.1.2.1.1.4.101.1", "0A:0A:02:0C"),
            vb("1.3.6.1.4.1.9.9.23.1.2.1.1.6.101.1", "SW-CISCO-2F"),
            vb("1.3.6.1.4.1.9.9.23.1.2.1.1.7.101.1", "GigabitEthernet1/0/48"),
            vb("1.3.6.1.4.1.9.9.23.1.2.1.1.8.101.1", "cisco C9200L"),
        ];

        let parsed = parse_snmp_neighbors(
            "SW-CORE-01",
            Some("10.10.0.11"),
            "h3c",
            &loc_ports,
            &if_names,
            &lldp_rem,
            &lldp_man,
            &cdp,
        );
        assert_eq!(parsed.len(), 2);
        let lldp_nb = parsed.iter().find(|n| n.protocol == "SNMP-LLDP").unwrap();
        assert_eq!(lldp_nb.local_port, "GigabitEthernet1/0/24");
        assert_eq!(lldp_nb.remote_device, "SW-AGG-01");
        assert_eq!(lldp_nb.remote_ip.as_deref(), Some("10.10.1.1"));

        let cdp_nb = parsed.iter().find(|n| n.protocol == "SNMP-CDP").unwrap();
        assert_eq!(cdp_nb.local_port, "GigabitEthernet0/1");
        assert_eq!(cdp_nb.remote_device, "SW-CISCO-2F");
        assert_eq!(cdp_nb.remote_ip.as_deref(), Some("10.10.2.12"));
    }

    #[test]
    fn infers_vendors_and_decodes_cdp_ipv4() {
        assert_eq!(infer_vendor_from_sys(Some("1.3.6.1.4.1.25506.1.1"), None), "h3c");
        assert_eq!(infer_vendor_from_sys(Some("1.3.6.1.4.1.2011.2.23"), None), "huawei");
        assert_eq!(infer_vendor_from_sys(None, Some("Cisco IOS Software")), "cisco");
        assert_eq!(decode_cdp_ipv4("0A:0A:00:01").as_deref(), Some("10.10.0.1"));
        assert_eq!(decode_cdp_ipv4("192.168.10.1").as_deref(), Some("192.168.10.1"));
        assert_eq!(decode_cdp_ipv4("127.0.0.1"), None);
    }
}
