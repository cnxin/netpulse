cmake_minimum_required(VERSION 3.22.1)
project(netpulse_icmp LANGUAGES C)

add_library(netpulse_icmp SHARED
  icmp_probe.c
)

target_compile_options(netpulse_icmp PRIVATE -O2 -Wall -Wextra)
