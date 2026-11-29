package api

import (
	"net"
	"strconv"

	"github.com/mayswind/ezbookkeeping/pkg/core"
	"github.com/mayswind/ezbookkeeping/pkg/errs"
	"github.com/mayswind/ezbookkeeping/pkg/log"
	"github.com/mayswind/ezbookkeeping/pkg/settings"
)

const wakeOnLanMagicPacketHeaderLength = 6
const wakeOnLanMagicPacketMacRepeatCount = 16
const wakeOnLanDefaultPort = 9
const wakeOnLanSendRepeatCount = 3

// WakeOnLanApi represents wake-on-lan api
type WakeOnLanApi struct {
	ApiUsingConfig
}

// Initialize a wake-on-lan api singleton instance
var (
	WakeOnLan = &WakeOnLanApi{
		ApiUsingConfig: ApiUsingConfig{
			container: settings.Container,
		},
	}
)

// WakeOnLanResponse represents the result of a wake-on-lan request
type WakeOnLanResponse struct {
	Sent          bool   `json:"sent"`
	MacAddress    string `json:"macAddress"`
	TargetAddress string `json:"targetAddress"`
	Port          uint16 `json:"port"`
	PacketsSent   int    `json:"packetsSent"`
}

// WakeHandler sends wake-on-lan magic packets to the configured machine
//
// 说明：目标地址应配置为目标机器的局域网 IP（单播）。ezBookkeeping 通常跑在
// Docker 默认桥接网络里，容器发出 UDP 广播包时内核不会把它转发到物理网卡
// （实测 NAS 上 iptables 放行后仍然如此），所以广播地址不可用，只能用单播。
// 单播要求宿主机邻居表里有目标 IP 的 ARP 记录，目标机器关机后需要静态 ARP。
func (a *WakeOnLanApi) WakeHandler(c *core.WebContext) (any, *errs.Error) {
	config := a.CurrentConfig()

	if config.WakeOnLanMacAddress == "" || config.WakeOnLanTargetAddress == "" {
		log.Warnf(c, "[wol.WakeHandler] wake on lan is not configured, please set EBK_WOL_MAC_ADDRESS and EBK_WOL_TARGET_ADDRESS")
		return nil, errs.ErrWakeOnLanNotConfigured
	}

	hardwareAddr, err := net.ParseMAC(config.WakeOnLanMacAddress)

	if err != nil || len(hardwareAddr) != 6 {
		log.Errorf(c, "[wol.WakeHandler] invalid mac address \"%s\"", config.WakeOnLanMacAddress)
		return nil, errs.ErrWakeOnLanMacAddressInvalid
	}

	port := config.WakeOnLanPort

	if port == 0 {
		port = wakeOnLanDefaultPort
	}

	packetsSent, err := sendWakeOnLanMagicPacket(hardwareAddr, config.WakeOnLanTargetAddress, port)

	if err != nil {
		log.Errorf(c, "[wol.WakeHandler] failed to send magic packet to \"%s\"(%s:%d), because %s", hardwareAddr.String(), config.WakeOnLanTargetAddress, port, err.Error())
		return nil, errs.ErrWakeOnLanSendFailed
	}

	log.Infof(c, "[wol.WakeHandler] magic packets sent to \"%s\"(%s:%d), count: %d", hardwareAddr.String(), config.WakeOnLanTargetAddress, port, packetsSent)

	return &WakeOnLanResponse{
		Sent:          true,
		MacAddress:    hardwareAddr.String(),
		TargetAddress: config.WakeOnLanTargetAddress,
		Port:          port,
		PacketsSent:   packetsSent,
	}, nil
}

// sendWakeOnLanMagicPacket builds the magic packet (6 x 0xFF + 16 x MAC) and sends it
func sendWakeOnLanMagicPacket(hardwareAddr net.HardwareAddr, targetAddress string, port uint16) (int, error) {
	payload := make([]byte, 0, wakeOnLanMagicPacketHeaderLength+wakeOnLanMagicPacketMacRepeatCount*len(hardwareAddr))

	for i := 0; i < wakeOnLanMagicPacketHeaderLength; i++ {
		payload = append(payload, 0xFF)
	}

	for i := 0; i < wakeOnLanMagicPacketMacRepeatCount; i++ {
		payload = append(payload, hardwareAddr...)
	}

	remoteAddr, err := net.ResolveUDPAddr("udp4", net.JoinHostPort(targetAddress, strconv.Itoa(int(port))))

	if err != nil {
		return 0, err
	}

	conn, err := net.ListenUDP("udp4", nil)

	if err != nil {
		return 0, err
	}

	defer conn.Close()

	// 单播不需要 SO_BROADCAST，但万一用户把目标地址配成广播地址也能发出去
	enableUdpBroadcast(conn)

	sent := 0

	for i := 0; i < wakeOnLanSendRepeatCount; i++ {
		if _, err = conn.WriteToUDP(payload, remoteAddr); err != nil {
			return sent, err
		}

		sent++
	}

	return sent, nil
}
