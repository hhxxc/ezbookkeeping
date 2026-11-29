//go:build windows

package api

import (
	"net"
)

// enableUdpBroadcast is a no-op on Windows: the development environment only
// sends unicast magic packets, and syscall.SetsockoptInt takes a Handle there.
func enableUdpBroadcast(conn *net.UDPConn) {
}
