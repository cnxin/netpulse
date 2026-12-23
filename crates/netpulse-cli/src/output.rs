use std::io::IsTerminal;

use serde::Serialize;

pub const EXIT_OK: i32 = 0;
pub const EXIT_DIAG_FAIL: i32 = 1;
pub const EXIT_BAD_ARGS: i32 = 2;
pub const EXIT_NET_ERR: i32 = 3;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OutputMode {
    Human,
    Json,
    Jsonl,
    Csv,
}

#[derive(Debug, Clone, Copy)]
pub struct Printer {
    pub mode: OutputMode,
    pub color: bool,
    pub quiet: bool,
}

impl Printer {
    pub fn new(json: bool, jsonl: bool, csv: bool, no_color: bool, quiet: bool) -> Self {
        let mode = if jsonl {
            OutputMode::Jsonl
        } else if json {
            OutputMode::Json
        } else if csv {
            OutputMode::Csv
        } else {
            OutputMode::Human
        };
        let env_no_color = std::env::var_os("NO_COLOR").is_some();
        let is_tty = std::io::stdout().is_terminal();
        Self {
            mode,
            color: mode == OutputMode::Human && is_tty && !no_color && !env_no_color,
            quiet,
        }
    }

    pub fn is_machine(&self) -> bool {
        self.mode != OutputMode::Human
    }

    pub fn green(&self, s: &str) -> String {
        if self.color {
            format!("\x1b[32m{s}\x1b[0m")
        } else {
            s.to_string()
        }
    }

    pub fn red(&self, s: &str) -> String {
        if self.color {
            format!("\x1b[31m{s}\x1b[0m")
        } else {
            s.to_string()
        }
    }

    pub fn yellow(&self, s: &str) -> String {
        if self.color {
            format!("\x1b[33m{s}\x1b[0m")
        } else {
            s.to_string()
        }
    }

    pub fn cyan(&self, s: &str) -> String {
        if self.color {
            format!("\x1b[36m{s}\x1b[0m")
        } else {
            s.to_string()
        }
    }

    pub fn dim(&self, s: &str) -> String {
        if self.color {
            format!("\x1b[2m{s}\x1b[0m")
        } else {
            s.to_string()
        }
    }

    pub fn bold(&self, s: &str) -> String {
        if self.color {
            format!("\x1b[1m{s}\x1b[0m")
        } else {
            s.to_string()
        }
    }

    pub fn header(&self, title: &str) {
        if self.quiet || self.is_machine() {
            return;
        }
        println!("{}", self.bold(&self.cyan(title)));
    }

    pub fn print_json<T: Serialize>(&self, val: &T) {
        match self.mode {
            OutputMode::Jsonl => {
                if let Ok(s) = serde_json::to_string(val) {
                    println!("{s}");
                }
            }
            _ => {
                if let Ok(s) = serde_json::to_string_pretty(val) {
                    println!("{s}");
                }
            }
        }
    }

    pub fn print_kv(&self, rows: &[(&str, String)]) {
        if self.is_machine() {
            return;
        }
        let max_k = rows
            .iter()
            .map(|(k, _)| display_width(k))
            .max()
            .unwrap_or(8);
        for (k, v) in rows {
            let pad = max_k.saturating_sub(display_width(k));
            println!("  {}{}: {}", self.dim(k), " ".repeat(pad), v);
        }
    }

    pub fn print_table(&self, headers: &[&str], rows: &[Vec<String>]) {
        use std::io::Write;
        let mut out = std::io::stdout().lock();
        if self.mode == OutputMode::Csv {
            if writeln!(
                out,
                "{}",
                headers
                    .iter()
                    .map(|h| csv_escape(h))
                    .collect::<Vec<_>>()
                    .join(",")
            )
            .is_err()
            {
                return;
            }
            for row in rows {
                if writeln!(
                    out,
                    "{}",
                    row.iter()
                        .map(|c| csv_escape(&strip_ansi(c)))
                        .collect::<Vec<_>>()
                        .join(",")
                )
                .is_err()
                {
                    return;
                }
            }
            return;
        }

        let cols = headers.len();
        let mut widths: Vec<usize> = headers.iter().map(|h| display_width(h)).collect();
        for row in rows {
            for (i, cell) in row.iter().take(cols).enumerate() {
                widths[i] = widths[i].max(display_width(&strip_ansi(cell)));
            }
        }

        let sep: Vec<String> = widths.iter().map(|&w| "─".repeat(w + 2)).collect();
        if !self.quiet {
            let hdr: Vec<String> = headers
                .iter()
                .enumerate()
                .map(|(i, h)| pad_cell(&self.bold(h), widths[i]))
                .collect();
            if writeln!(out, " {} ", hdr.join(" │ ")).is_err() {
                return;
            }
            if writeln!(out, "{}", sep.join("┼")).is_err() {
                return;
            }
        }
        for row in rows {
            let line: Vec<String> = (0..cols)
                .map(|i| {
                    let cell = row.get(i).map(String::as_str).unwrap_or("");
                    pad_cell(cell, widths[i])
                })
                .collect();
            if writeln!(out, " {} ", line.join(" │ ")).is_err() {
                return;
            }
        }
    }
}

pub fn csv_escape(s: &str) -> String {
    if s.contains([',', '"', '\n', '\r']) {
        format!("\"{}\"", s.replace('"', "\"\""))
    } else {
        s.to_string()
    }
}

pub fn strip_ansi(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut chars = s.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '\x1b' && chars.peek() == Some(&'[') {
            chars.next();
            for nc in chars.by_ref() {
                if nc.is_ascii_alphabetic() {
                    break;
                }
            }
        } else {
            out.push(c);
        }
    }
    out
}

pub fn display_width(s: &str) -> usize {
    s.chars()
        .map(|c| {
            let cp = c as u32;
            if (0x1100..=0x115F).contains(&cp)
                || (0x2E80..=0xA4CF).contains(&cp)
                || (0xAC00..=0xD7A3).contains(&cp)
                || (0xF900..=0xFAFF).contains(&cp)
                || (0xFE10..=0xFE6F).contains(&cp)
                || (0xFF00..=0xFF60).contains(&cp)
                || (0x20000..=0x2FFFD).contains(&cp)
            {
                2
            } else {
                1
            }
        })
        .sum()
}

fn pad_cell(s: &str, width: usize) -> String {
    let visible = display_width(&strip_ansi(s));
    let pad = width.saturating_sub(visible);
    format!("{s}{}", " ".repeat(pad))
}
