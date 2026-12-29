module slsknet

import net
import os
import time

fn test_dial_timeout_connects() {
	mut l := net.listen_tcp(.ip, '127.0.0.1:0')!
	defer {
		l.close() or {}
	}
	port := l.addr()!.port()!
	mut tc := dial_timeout('127.0.0.1:${port}', 2 * time.second)!
	mut srv := l.accept()!
	tc.write('ping'.bytes())!
	mut buf := []u8{len: 4}
	srv.set_read_timeout(2 * time.second)
	n := srv.read(mut buf)!
	assert buf[..n].bytestr() == 'ping'
	tc.close()!
	srv.close()!
}

fn test_dial_timeout_refused() {
	mut l := net.listen_tcp(.ip, '127.0.0.1:0')!
	port := l.addr()!.port()!
	l.close()!
	sw := time.new_stopwatch()
	dial_timeout('127.0.0.1:${port}', 5 * time.second) or {
		assert sw.elapsed() < 2 * time.second
		return
	}
	assert false, 'connect to a closed port succeeded'
}

fn test_dial_timeout_gives_up_on_dropped_syn() {
	$if !linux {
		return
	}
	// a listener that never accepts drops SYNs once its backlog is full
	mut l := net.listen_tcp(.ip, '127.0.0.1:0', backlog: 0)!
	defer {
		l.close() or {}
	}
	port := l.addr()!.port()!
	mut held := []&net.TcpConn{}
	defer {
		for mut h in held {
			h.close() or {}
		}
	}
	for _ in 0 .. 16 {
		fds := os.ls('/proc/self/fd')!.len
		sw := time.new_stopwatch()
		tc := dial_timeout('127.0.0.1:${port}', 300 * time.millisecond) or {
			assert err.msg().contains('timed out')
			assert sw.elapsed() < 2 * time.second
			// the abandoned socket must be closed, not left connecting in the background
			assert os.ls('/proc/self/fd')!.len == fds
			return
		}
		held << tc
	}
	assert false, 'the backlog never filled up'
}
