//go:build !windows

package api

import (
	"net"
	"syscall"
)

// enableUdpBroadcast enables SO_BROADCAST on the UDP socket so that the magic
// packet can also be delivered when the target address is a broadcast address.
func enableUdpBroadcast(conn *net.UDPConn) {
	rawConn, err := conn.SyscallConn()

	if err != nil {
		return
	}

	_ = rawConn.Control(func(fd uintptr) {
		_ = syscall.SetsockoptInt(int(fd), syscall.SOL_SOCKET, syscall.SO_BROADCAST, 1)
	})
}
