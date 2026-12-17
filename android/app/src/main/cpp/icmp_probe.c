#include <arpa/inet.h>
#include <errno.h>
#include <jni.h>
#include <linux/errqueue.h>
#include <netinet/icmp6.h>
#include <netinet/in.h>
#include <netinet/ip_icmp.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#ifndef SOL_IP
#define SOL_IP IPPROTO_IP
#endif
#ifndef SOL_IPV6
#define SOL_IPV6 IPPROTO_IPV6
#endif
#ifndef IP_RECVERR
#define IP_RECVERR 11
#endif
#ifndef IPV6_RECVERR
#define IPV6_RECVERR 25
#endif
#ifndef SO_EE_ORIGIN_ICMP
#define SO_EE_ORIGIN_ICMP 2
#endif
#ifndef SO_EE_ORIGIN_ICMP6
#define SO_EE_ORIGIN_ICMP6 3
#endif
#ifndef ICMP_TIME_EXCEEDED
#define ICMP_TIME_EXCEEDED 11
#endif
#ifndef ICMP_DEST_UNREACH
#define ICMP_DEST_UNREACH 3
#endif
#ifndef ICMP_ECHO
#define ICMP_ECHO 8
#endif
#ifndef ICMP_ECHOREPLY
#define ICMP_ECHOREPLY 0
#endif
#ifndef ICMP6_TIME_EXCEEDED
#define ICMP6_TIME_EXCEEDED 3
#endif
#ifndef ICMP6_DST_UNREACH
#define ICMP6_DST_UNREACH 1
#endif
#ifndef ICMP6_ECHO_REQUEST
#define ICMP6_ECHO_REQUEST 128
#endif
#ifndef ICMP6_ECHO_REPLY
#define ICMP6_ECHO_REPLY 129
#endif

static double monotonic_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1000000.0;
}

static uint16_t icmp_checksum(const uint8_t *data, size_t len) {
  uint32_t sum = 0;
  size_t i = 0;
  while (i + 1 < len) {
    sum += ((uint32_t)data[i] << 8) | (uint32_t)data[i + 1];
    i += 2;
  }
  if (i < len) {
    sum += (uint32_t)data[i] << 8;
  }
  while (sum >> 16) {
    sum = (sum & 0xFFFFu) + (sum >> 16);
  }
  return (uint16_t)(~sum);
}

static void sanitize_msg(char *dst, size_t dst_size, const char *src) {
  if (dst_size == 0) return;
  if (!src) {
    dst[0] = '\0';
    return;
  }
  size_t j = 0;
  for (size_t i = 0; src[i] != '\0' && j + 1 < dst_size; i++) {
    char c = src[i];
    if (c == '|' || c == '\n' || c == '\r') c = ' ';
    dst[j++] = c;
  }
  dst[j] = '\0';
}

static jstring make_result(JNIEnv *env, const char *status, const char *ip,
                           double rtt_ms, int code, const char *msg) {
  char safe_msg[160];
  sanitize_msg(safe_msg, sizeof(safe_msg), msg);
  char out[384];
  if (rtt_ms >= 0.0) {
    snprintf(out, sizeof(out), "%s|%s|%.3f|%d|%s", status, ip ? ip : "",
             rtt_ms, code, safe_msg);
  } else {
    snprintf(out, sizeof(out), "%s|%s||%d|%s", status, ip ? ip : "", code,
             safe_msg);
  }
  return (*env)->NewStringUTF(env, out);
}

static void format_sockaddr_ip(const struct sockaddr *sa, char *buf,
                               size_t len) {
  buf[0] = '\0';
  if (!sa) return;
  if (sa->sa_family == AF_INET) {
    const struct sockaddr_in *s4 = (const struct sockaddr_in *)sa;
    inet_ntop(AF_INET, &s4->sin_addr, buf, (socklen_t)len);
  } else if (sa->sa_family == AF_INET6) {
    const struct sockaddr_in6 *s6 = (const struct sockaddr_in6 *)sa;
    inet_ntop(AF_INET6, &s6->sin6_addr, buf, (socklen_t)len);
  }
}

JNIEXPORT jstring JNICALL Java_com_cnxin_netpulse_MainActivity_nativeProbeHop(
    JNIEnv *env, jobject thiz, jstring j_ip, jint ttl, jint seq,
    jint timeout_ms, jboolean j_is_ipv6, jboolean j_is_udp) {
  (void)thiz;
  if (!j_ip) {
    return make_result(env, "error", "", -1.0, EINVAL, "empty ip");
  }
  const char *ip = (*env)->GetStringUTFChars(env, j_ip, NULL);
  if (!ip) {
    return make_result(env, "error", "", -1.0, ENOMEM, "oom");
  }

  const int is_ipv6 = (j_is_ipv6 == JNI_TRUE);
  const int is_udp = (j_is_udp == JNI_TRUE);
  const int family = is_ipv6 ? AF_INET6 : AF_INET;
  const int proto = is_udp ? IPPROTO_UDP : (is_ipv6 ? IPPROTO_ICMPV6 : IPPROTO_ICMP);

  struct sockaddr_storage dst;
  memset(&dst, 0, sizeof(dst));
  socklen_t dst_len = 0;
  uint16_t udp_port = (uint16_t)(33434 + ((ttl + seq) & 0x3F));

  if (is_ipv6) {
    struct sockaddr_in6 *s6 = (struct sockaddr_in6 *)&dst;
    s6->sin6_family = AF_INET6;
    s6->sin6_port = is_udp ? htons(udp_port) : 0;
    if (inet_pton(AF_INET6, ip, &s6->sin6_addr) != 1) {
      (*env)->ReleaseStringUTFChars(env, j_ip, ip);
      return make_result(env, "error", "", -1.0, EINVAL, "invalid ipv6");
    }
    dst_len = sizeof(struct sockaddr_in6);
  } else {
    struct sockaddr_in *s4 = (struct sockaddr_in *)&dst;
    s4->sin_family = AF_INET;
    s4->sin_port = is_udp ? htons(udp_port) : 0;
    if (inet_pton(AF_INET, ip, &s4->sin_addr) != 1) {
      (*env)->ReleaseStringUTFChars(env, j_ip, ip);
      return make_result(env, "error", "", -1.0, EINVAL, "invalid ipv4");
    }
    dst_len = sizeof(struct sockaddr_in);
  }
  (*env)->ReleaseStringUTFChars(env, j_ip, ip);

  int fd = socket(family, SOCK_DGRAM, proto);
  if (fd < 0) {
    int err = errno;
    const char *st = (err == EACCES || err == EPERM || err == EPROTONOSUPPORT ||
                      err == EAFNOSUPPORT)
                         ? "unsupported"
                         : "error";
    return make_result(env, st, "", -1.0, err, strerror(err));
  }

  int ttl_val = ttl < 1 ? 1 : (ttl > 255 ? 255 : ttl);
  if (is_ipv6) {
    setsockopt(fd, IPPROTO_IPV6, IPV6_UNICAST_HOPS, &ttl_val, sizeof(ttl_val));
  } else {
    setsockopt(fd, IPPROTO_IP, IP_TTL, &ttl_val, sizeof(ttl_val));
  }

  int recverr = 1;
  if (setsockopt(fd, is_ipv6 ? SOL_IPV6 : SOL_IP,
                 is_ipv6 ? IPV6_RECVERR : IP_RECVERR, &recverr,
                 sizeof(recverr)) < 0) {
    int err = errno;
    close(fd);
    return make_result(env, "unsupported", "", -1.0, err, strerror(err));
  }

  uint16_t seq16 = (uint16_t)(seq & 0xFFFF);
  uint8_t pkt[16];
  memset(pkt, 0, sizeof(pkt));
  size_t pkt_len = sizeof(pkt);
  if (is_udp) {
    memcpy(pkt, "NPTR201", 7);
    pkt[7] = (uint8_t)ttl_val;
    pkt[8] = (uint8_t)(seq16 >> 8);
    pkt[9] = (uint8_t)(seq16 & 0xFF);
    pkt_len = 12;
  } else {
    uint16_t id16 = (uint16_t)((seq ^ 0x4E50) & 0xFFFF);
    pkt[0] = (uint8_t)(is_ipv6 ? ICMP6_ECHO_REQUEST : ICMP_ECHO);
    pkt[1] = 0;
    pkt[2] = 0;
    pkt[3] = 0;
    pkt[4] = (uint8_t)(id16 >> 8);
    pkt[5] = (uint8_t)(id16 & 0xFF);
    pkt[6] = (uint8_t)(seq16 >> 8);
    pkt[7] = (uint8_t)(seq16 & 0xFF);
    memcpy(pkt + 8, "NP201", 5);
    if (!is_ipv6) {
      uint16_t csum = icmp_checksum(pkt, pkt_len);
      pkt[2] = (uint8_t)(csum >> 8);
      pkt[3] = (uint8_t)(csum & 0xFF);
    }
  }

  double start_ms = monotonic_ms();
  ssize_t sent = sendto(fd, pkt, pkt_len, 0, (const struct sockaddr *)&dst, dst_len);
  if (sent < 0) {
    int err = errno;
    close(fd);
    const char *st = (err == EACCES || err == EPERM) ? "unsupported" : "error";
    return make_result(env, st, "", -1.0, err, strerror(err));
  }

  double deadline_ms = start_ms + (double)(timeout_ms < 100 ? 100 : timeout_ms);
  int empty_err_retries = 0;

  while (1) {
    double rem_d = deadline_ms - monotonic_ms();
    if (rem_d <= 0.0) {
      close(fd);
      return make_result(env, "timeout", "", -1.0, 0, "");
    }
    int rem_ms = (int)rem_d + 1;
    struct pollfd pfd;
    pfd.fd = fd;
    pfd.events = POLLIN | POLLERR;
    pfd.revents = 0;

    int pr = poll(&pfd, 1, rem_ms);
    if (pr < 0) {
      if (errno == EINTR) continue;
      int err = errno;
      close(fd);
      return make_result(env, "error", "", -1.0, err, strerror(err));
    }
    if (pr == 0) {
      close(fd);
      return make_result(env, "timeout", "", -1.0, 0, "");
    }

    double now_ms = monotonic_ms();
    double rtt_ms = now_ms - start_ms;
    if (rtt_ms < 0.05) rtt_ms = 0.05;

    if (pfd.revents & POLLERR) {
      uint8_t err_data[512];
      union {
        char buf[512];
        struct cmsghdr align;
      } ctrl;
      struct sockaddr_storage from;
      struct iovec iov;
      iov.iov_base = err_data;
      iov.iov_len = sizeof(err_data);
      struct msghdr msg;
      memset(&msg, 0, sizeof(msg));
      msg.msg_name = &from;
      msg.msg_namelen = sizeof(from);
      msg.msg_iov = &iov;
      msg.msg_iovlen = 1;
      msg.msg_control = ctrl.buf;
      msg.msg_controllen = sizeof(ctrl.buf);

      ssize_t rn = recvmsg(fd, &msg, MSG_ERRQUEUE | MSG_DONTWAIT);
      if (rn < 0) {
        int so_err = 0;
        socklen_t so_len = sizeof(so_err);
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &so_err, &so_len);
        if (++empty_err_retries > 8) {
          close(fd);
          return make_result(env, "timeout", "", -1.0, so_err, "");
        }
        continue;
      }
      empty_err_retries = 0;

      for (struct cmsghdr *cmsg = CMSG_FIRSTHDR(&msg); cmsg != NULL;
           cmsg = CMSG_NXTHDR(&msg, cmsg)) {
        int match_v4 = (!is_ipv6 && cmsg->cmsg_level == SOL_IP &&
                        cmsg->cmsg_type == IP_RECVERR);
        int match_v6 = (is_ipv6 && cmsg->cmsg_level == SOL_IPV6 &&
                        cmsg->cmsg_type == IPV6_RECVERR);
        if (!match_v4 && !match_v6) continue;

        struct sock_extended_err ee;
        if (cmsg->cmsg_len < CMSG_LEN(sizeof(ee))) continue;
        memcpy(&ee, CMSG_DATA(cmsg), sizeof(ee));

        char offender_ip[INET6_ADDRSTRLEN];
        offender_ip[0] = '\0';
        const struct sock_extended_err *ee_ptr =
            (const struct sock_extended_err *)CMSG_DATA(cmsg);
        if ((ee.ee_origin == SO_EE_ORIGIN_ICMP &&
             cmsg->cmsg_len >=
                 CMSG_LEN(sizeof(ee) + sizeof(struct sockaddr_in))) ||
            (ee.ee_origin == SO_EE_ORIGIN_ICMP6 &&
             cmsg->cmsg_len >=
                 CMSG_LEN(sizeof(ee) + sizeof(struct sockaddr_in6)))) {
          format_sockaddr_ip(SO_EE_OFFENDER(ee_ptr), offender_ip,
                             sizeof(offender_ip));
        }

        if (ee.ee_origin == SO_EE_ORIGIN_ICMP) {
          if (ee.ee_type == ICMP_TIME_EXCEEDED) {
            close(fd);
            return make_result(env, "ttl_exceeded", offender_ip, rtt_ms,
                               ee.ee_code, "");
          }
          if (ee.ee_type == ICMP_DEST_UNREACH) {
            close(fd);
            return make_result(env, "dest_unreach", offender_ip, rtt_ms,
                               ee.ee_code, "");
          }
        } else if (ee.ee_origin == SO_EE_ORIGIN_ICMP6) {
          if (ee.ee_type == ICMP6_TIME_EXCEEDED) {
            close(fd);
            return make_result(env, "ttl_exceeded", offender_ip, rtt_ms,
                               ee.ee_code, "");
          }
          if (ee.ee_type == ICMP6_DST_UNREACH) {
            close(fd);
            return make_result(env, "dest_unreach", offender_ip, rtt_ms,
                               ee.ee_code, "");
          }
        }
      }
      if (!(pfd.revents & POLLIN)) continue;
    }

    if (pfd.revents & POLLIN) {
      uint8_t buf[1024];
      struct sockaddr_storage from;
      socklen_t from_len = sizeof(from);
      ssize_t rn = recvfrom(fd, buf, sizeof(buf), MSG_DONTWAIT,
                            (struct sockaddr *)&from, &from_len);
      if (rn <= 0) continue;

      char sender_ip[INET6_ADDRSTRLEN];
      format_sockaddr_ip((const struct sockaddr *)&from, sender_ip,
                         sizeof(sender_ip));

      if (is_udp) {
        close(fd);
        return make_result(env, "reply", sender_ip, rtt_ms, 0, "");
      }

      if (is_ipv6) {
        if (rn >= 8 && buf[0] == ICMP6_ECHO_REPLY) {
          uint16_t rseq = (uint16_t)(((uint16_t)buf[6] << 8) | buf[7]);
          if (rseq == seq16) {
            close(fd);
            return make_result(env, "reply", sender_ip, rtt_ms, 0, "");
          }
        }
      } else {
        ssize_t ihl = 0;
        if (rn >= 20 && (buf[0] >> 4) == 4 && (buf[0] & 0x0F) >= 5) {
          ihl = (ssize_t)(buf[0] & 0x0F) * 4;
        }
        if (rn >= ihl + 8 && buf[ihl] == ICMP_ECHOREPLY) {
          uint16_t rseq =
              (uint16_t)(((uint16_t)buf[ihl + 6] << 8) | buf[ihl + 7]);
          if (rseq == seq16) {
            close(fd);
            return make_result(env, "reply", sender_ip, rtt_ms, 0, "");
          }
        }
      }
    }
  }
}
