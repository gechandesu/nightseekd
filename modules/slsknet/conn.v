module slsknet

import net
import sync
import time
import modules.proto

// Conn is a TCP connection with a write lock and idempotent close.
@[heap]
pub struct Conn {
pub mut:
	tc       &net.TcpConn = unsafe { nil }
	username string // remote user name, if known
	typ      string // P, F or D
	incoming bool
mut:
	wmu    &sync.Mutex = sync.new_mutex()
	cmu    &sync.Mutex = sync.new_mutex()
	closed bool
}

pub fn new_conn(tc &net.TcpConn, username string, typ string, incoming bool) &Conn {
	return &Conn{
		tc:       tc
		username: username
		typ:      typ
		incoming: incoming
	}
}

// send writes bytes atomically with respect to other senders.
pub fn (mut c Conn) send(data []u8) ! {
	c.wmu.lock()
	defer {
		c.wmu.unlock()
	}
	if c.is_closed() {
		return error('connection closed')
	}
	c.tc.write(data)!
}

// read_frame reads one length-prefixed message.
pub fn (mut c Conn) read_frame() ![]u8 {
	return proto.read_frame(mut c.tc)
}

// read_frame_max reads one length-prefixed message of at most `max` bytes.
pub fn (mut c Conn) read_frame_max(max int) ![]u8 {
	return proto.read_frame_max(mut c.tc, max)
}

pub fn (mut c Conn) set_read_timeout(d time.Duration) {
	c.tc.set_read_timeout(d)
}

pub fn (mut c Conn) set_write_timeout(d time.Duration) {
	c.tc.set_write_timeout(d)
}

pub fn (mut c Conn) is_closed() bool {
	c.cmu.lock()
	v := c.closed
	c.cmu.unlock()
	return v
}

pub fn (mut c Conn) close() {
	c.cmu.lock()
	if c.closed {
		c.cmu.unlock()
		return
	}
	c.closed = true
	c.cmu.unlock()
	c.tc.close() or {}
}

pub fn (mut c Conn) remote_ip() string {
	return c.tc.peer_ip() or { '?' }
}

// dial_timeout connects with a connect timeout. net.dial_tcp cannot be used: its blocking
// connect() ignores timeouts and hangs for minutes on hosts that drop SYN packets.
pub fn dial_timeout(addr string, timeout time.Duration) !&net.TcpConn {
	addrs := net.resolve_addrs_fuzzy(addr, .tcp)!
	deadline := time.now().add(timeout)
	mut last_err := 'no usable address'
	for a in addrs {
		mut s := net.new_tcp_socket(a.family())!
		connect_until(s.handle, a, deadline) or {
			last_err = err.msg()
			net.close(s.handle) or {}
			continue
		}
		mut tc := &net.TcpConn{
			sock:          s
			read_timeout:  net.tcp_default_read_timeout
			write_timeout: net.tcp_default_write_timeout
		}
		tc.set_read_timeout(net.tcp_default_read_timeout)
		return tc
	}
	return error('connect to ${addr} failed: ${last_err}')
}

// connect_until performs a non-blocking connect and leaves the socket in blocking mode on success.
fn connect_until(handle int, a net.Addr, deadline time.Time) ! {
	net.set_blocking(handle, false)!
	if C.connect(handle, voidptr(&a), a.len()) != 0 {
		code := net.error_code()
		$if windows {
			if code != net.error_ewouldblock {
				net.wrap_error(code)!
			}
		} $else {
			if code != net.error_einprogress && code != C.EINTR {
				net.wrap_error(code)!
			}
		}
		wait_connected(handle, deadline)!
	}
	net.set_blocking(handle, true)!
}

// wait_connected waits until a pending connect finishes or the deadline passes.
fn wait_connected(handle int, deadline time.Time) ! {
	$if !windows {
		if handle >= C.FD_SETSIZE {
			return error('socket handle exceeds FD_SETSIZE')
		}
	}
	for {
		left := deadline - time.now()
		if left <= 0 {
			return error('timed out')
		}
		wset := C.fd_set{}
		eset := C.fd_set{}
		C.FD_ZERO(&wset)
		C.FD_SET(handle, &wset)
		// Windows reports a failed connect only through the exception set
		C.FD_ZERO(&eset)
		C.FD_SET(handle, &eset)
		secs := left / time.second
		tv := C.timeval{
			tv_sec:  u64(secs)
			tv_usec: u64(time.Duration(left - secs * time.second).microseconds())
		}
		n := C.select(handle + 1, unsafe { nil }, &wset, &eset, &tv)
		if n > 0 {
			break
		}
		if n < 0 {
			code := net.error_code()
			if code != C.EINTR {
				net.wrap_error(code)!
			}
		}
	}
	so_err := i32(0)
	len := u32(sizeof(so_err))
	if C.getsockopt(handle, C.SOL_SOCKET, C.SO_ERROR, &so_err, &len) != 0 {
		net.wrap_error(net.error_code())!
	}
	net.wrap_error(int(so_err))!
}
