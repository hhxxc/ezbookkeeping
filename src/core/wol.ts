export interface WakeOnLanResponse {
    readonly sent: boolean;
    readonly macAddress: string;
    readonly targetAddress: string;
    readonly port: number;
    readonly packetsSent: number;
}
