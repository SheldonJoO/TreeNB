#!/usr/bin/env python3
"""TreeNB[ldprobe]: 给 idevice 的 TcpProvider::connect 注入 ldprobe 传输层。

原理与 zhosix/ldprobe (AGPL-3.0) poc/LDProbe/ProbeApp.swift 一致：
  AF_INET6 + IPV6_V6ONLY=0 + IPV6_BOUND_IF=lo0 + bind(::ffff:<本机 en0/bridge100 IP>)
  + connect(::ffff:<本机 IP>:port)，绕过 iOS 沙盒对 62078 的 EPERM。

上游 TcpProvider::connect 用标准 TcpStream::connect，无 IPV6_BOUND_IF，
所以 Swift 侧改端口/建 62079 桥都无效——端口根本不经过 Swift 的 sockaddr。
"""
import sys

MARKER = "TreeNB[ldprobe]"
CONNECT_OLD = "            let stream = TcpStream::connect(socket_addr).await?;"

HELPERS = r'''
// TreeNB[ldprobe]: 按 zhosix/ldprobe PoC 构造可绕过 iOS 沙盒 62078 限制的 TCP 连接。
// 仅在 iOS 上启用；其它平台保持上游标准 TcpStream::connect。
#[cfg(target_os = "ios")]
mod treenb_ldprobe {
    use std::ffi::{CStr, c_char, c_int, c_void};
    use std::io;
    use std::mem;
    use std::net::TcpStream;
    use std::os::fd::{FromRawFd, RawFd};

    struct FdGuard(RawFd);
    impl Drop for FdGuard {
        fn drop(&mut self) {
            if self.0 >= 0 {
                unsafe { libc::close(self.0) };
            }
        }
    }

    struct IfAddrsGuard(*mut libc::ifaddrs);
    impl Drop for IfAddrsGuard {
        fn drop(&mut self) {
            unsafe { libc::freeifaddrs(self.0) };
        }
    }

    fn set_opt(fd: RawFd, level: c_int, opt: c_int, val: c_int) -> io::Result<()> {
        let rc = unsafe {
            libc::setsockopt(
                fd,
                level,
                opt,
                &val as *const c_int as *const c_void,
                mem::size_of::<c_int>() as libc::socklen_t,
            )
        };
        if rc != 0 { Err(io::Error::last_os_error()) } else { Ok(()) }
    }

    fn set_opt_uint(fd: RawFd, level: c_int, opt: c_int, val: libc::c_uint) -> io::Result<()> {
        let rc = unsafe {
            libc::setsockopt(
                fd,
                level,
                opt,
                &val as *const libc::c_uint as *const c_void,
                mem::size_of::<libc::c_uint>() as libc::socklen_t,
            )
        };
        if rc != 0 { Err(io::Error::last_os_error()) } else { Ok(()) }
    }

    /// 按 PoC 的 rankedIPv4Candidates 顺序取本机 IPv4：en0 > bridge100(热点) > 其它非 pdp/utun。
    fn local_ipv4() -> io::Result<[u8; 4]> {
        unsafe {
            let mut ifap: *mut libc::ifaddrs = std::ptr::null_mut();
            if libc::getifaddrs(&mut ifap) != 0 {
                return Err(io::Error::last_os_error());
            }
            let _guard = IfAddrsGuard(ifap);
            let mut fallback: Option<[u8; 4]> = None;
            let mut cursor = ifap;
            while !cursor.is_null() {
                let entry = &*cursor;
                cursor = entry.ifa_next;
                if entry.ifa_addr.is_null() { continue; }
                if (*entry.ifa_addr).sa_family != libc::AF_INET as libc::sa_family_t { continue; }
                let flags = entry.ifa_flags;
                if flags & (libc::IFF_UP as u32) == 0 { continue; }
                let name = if entry.ifa_name.is_null() {
                    ""
                } else {
                    CStr::from_ptr(entry.ifa_name as *const c_char).to_str().unwrap_or("")
                };
                if name.starts_with("pdp")
                    || name.starts_with("utun")
                    || name.starts_with("ipsec")
                    || name.starts_with("lo")
                {
                    continue;
                }
                let sin = &*(entry.ifa_addr as *const libc::sockaddr_in);
                let ip = sin.sin_addr.s_addr.to_ne_bytes();
                if ip[0] == 0 { continue; }
                if name == "en0" { return Ok(ip); }
                if name.starts_with("bridge") { return Ok(ip); }
                if fallback.is_none() { fallback = Some(ip); }
            }
            fallback.ok_or_else(|| io::Error::new(io::ErrorKind::AddrNotAvailable, "no usable IPv4 interface"))
        }
    }

    fn mapped_v4(ip: [u8; 4]) -> libc::in6_addr {
        let mut a: libc::in6_addr = unsafe { mem::zeroed() };
        a.s6_addr[10] = 0xff;
        a.s6_addr[11] = 0xff;
        a.s6_addr[12..16].copy_from_slice(&ip);
        a
    }

    pub fn connect(port: u16) -> io::Result<TcpStream> {
        let local_v4 = local_ipv4()?;
        let mapped = mapped_v4(local_v4);
        unsafe {
            let fd = libc::socket(libc::AF_INET6, libc::SOCK_STREAM, 0);
            if fd < 0 { return Err(io::Error::last_os_error()); }
            let mut guard = FdGuard(fd);

            set_opt(fd, libc::SOL_SOCKET, libc::SO_NOSIGPIPE, 1)?;
            set_opt(fd, libc::IPPROTO_IPV6, libc::IPV6_V6ONLY, 0)?;
            let lo0 = libc::if_nametoindex(c"lo0".as_ptr());
            if lo0 != 0 {
                set_opt_uint(fd, libc::IPPROTO_IPV6, libc::IPV6_BOUND_IF, lo0)?;
            }

            // 源地址绑定 ::ffff:<本机 IPv4>，通过 lockdownd 的 peer/source 检查。
            let mut src: libc::sockaddr_in6 = mem::zeroed();
            src.sin6_len = mem::size_of::<libc::sockaddr_in6>() as u8;
            src.sin6_family = libc::AF_INET6 as libc::sa_family_t;
            src.sin6_addr = mapped;
            if libc::bind(
                fd,
                &src as *const libc::sockaddr_in6 as *const libc::sockaddr,
                mem::size_of::<libc::sockaddr_in6>() as libc::socklen_t,
            ) != 0 {
                return Err(io::Error::last_os_error());
            }

            let flags = libc::fcntl(fd, libc::F_GETFL, 0);
            if flags < 0 || libc::fcntl(fd, libc::F_SETFL, flags | libc::O_NONBLOCK) != 0 {
                return Err(io::Error::last_os_error());
            }

            let mut dst: libc::sockaddr_in6 = mem::zeroed();
            dst.sin6_len = mem::size_of::<libc::sockaddr_in6>() as u8;
            dst.sin6_family = libc::AF_INET6 as libc::sa_family_t;
            dst.sin6_port = port.to_be();
            dst.sin6_addr = mapped;
            let rc = libc::connect(
                fd,
                &dst as *const libc::sockaddr_in6 as *const libc::sockaddr,
                mem::size_of::<libc::sockaddr_in6>() as libc::socklen_t,
            );
            if rc != 0 {
                let err = io::Error::last_os_error();
                let raw = err.raw_os_error().unwrap_or(0);
                if raw != libc::EINPROGRESS && raw != libc::EWOULDBLOCK {
                    return Err(err);
                }
                let mut pfd = libc::pollfd { fd, events: libc::POLLOUT, revents: 0 };
                let polled = libc::poll(&mut pfd, 1, 700);
                if polled <= 0 {
                    return Err(io::Error::new(io::ErrorKind::TimedOut, "ldprobe connect timed out"));
                }
                let mut so_err: c_int = 0;
                let mut len = mem::size_of::<c_int>() as libc::socklen_t;
                libc::getsockopt(fd, libc::SOL_SOCKET, libc::SO_ERROR, &mut so_err as *mut c_int as *mut c_void, &mut len);
                if so_err != 0 {
                    return Err(io::Error::from_raw_os_error(so_err));
                }
            }

            let stream = TcpStream::from_raw_fd(guard.0);
            guard.0 = -1;
            stream.set_nonblocking(false)?;
            Ok(stream)
        }
    }
}

#[cfg(target_os = "ios")]
pub fn ldprobe_connect(_addr: IpAddr, port: u16) -> std::io::Result<TcpStream> {
    treenb_ldprobe::connect(port).and_then(TcpStream::from_std)
}
'''


def main() -> None:
    path = sys.argv[1]
    src = open(path, encoding="utf-8").read()
    if MARKER in src:
        print("  provider.rs: TreeNB[ldprobe] 已注入")
        return
    if CONNECT_OLD not in src:
        raise SystemExit("D12 锚点未命中，上游 provider.rs 结构已变")
    src = src.replace(
        "use std::net::{IpAddr, SocketAddr, SocketAddrV6};",
        "use std::net::{IpAddr, SocketAddr, SocketAddrV6};",
        1,
    )
    src = src.replace(
        CONNECT_OLD,
        "#[cfg(target_os = \"ios\")]\n"
        "            let _ = socket_addr;\n"
        "            let stream = ldprobe_connect(addr, port)?;\n"
        "#[cfg(not(target_os = \"ios\"))]\n"
        + CONNECT_OLD,
        1,
    )
    src = src.rstrip() + "\n" + HELPERS
    open(path, "w", encoding="utf-8").write(src)
    print("  provider.rs: TreeNB[ldprobe] TcpProvider::connect 已注入")


if __name__ == "__main__":
    main()
