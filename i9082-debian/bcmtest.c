/*
 * bcmtest - minimal userspace listener for Broadcom FUSE RPC (/dev/bcm_irpc)
 * Registers a telephony (CAPI2 packet interface 0) RPC client, then polls
 * for incoming packets for a while and hex-dumps whatever the CP sends us.
 *
 * ABI mirrors drivers/char/broadcom/include/linux/broadcom/rpc_ipc_kernel.h
 * (RPC_SERVER_IOC_MAGIC 0xFA) in the zhaf 6.12.121 tree.
 *
 * Usage: bcmtest [seconds] [clientId] [packetInterface]
 *   defaults: 30 210 0
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <time.h>
#include <sys/ioctl.h>

#define RPC_SERVER_IOC_MAGIC 0xFA

typedef struct {
	uint8_t rpcClientID;
	int interfaceType;
	void *dataIndFunc;
	void *flowIndFunc;
	void *rpcNotificationFunc;
} rpc_pkt_reg_ind_t;

typedef struct {
	uint8_t rpcClientID;
	int interfaceType;
} rpc_pkt_dereg_ind_t;

typedef struct {
	uint8_t clientId;
	uint32_t waitTime;
	uint8_t isEmpty;
} rpc_pkt_avail_t;

typedef struct {
	int interfaceType;
	uint8_t channel;
	void *dataBufHandle;
	uint32_t len;
	uint8_t clientId;
	int type;		/* RpcCbkType_t: 0=rx data, 1=flow, 2=cp reset */
	int event;		/* RPC_FlowCtrlEvent_t */
	void *dataIndFunc;
	void *flowIndFunc;
	void *rpcNotificationFunc;
} rpc_pkt_rx_buf_t;

typedef struct {
	uint8_t clientId;
	void *userBuf;
	uint32_t userBufLen;
	void *dataBufHandle;
	int32_t retVal;
	int interfaceType;
	uint8_t channel;
} rpc_pkt_user_buf_t;

typedef struct {
	void *dataBufHandle;
	int32_t retVal;
	uint8_t clientId;
} rpc_pkt_free_buf_t;

#define RPC_PKT_REGISTER_DATA_IND_IOC \
	_IOWR(RPC_SERVER_IOC_MAGIC, 1, rpc_pkt_reg_ind_t)
#define RPC_PKT_FREE_BUFFER_IOC \
	_IOWR(RPC_SERVER_IOC_MAGIC, 3, rpc_pkt_free_buf_t)
#define RPC_RX_BUFFER_IOC \
	_IOWR(RPC_SERVER_IOC_MAGIC, 4, rpc_pkt_rx_buf_t)
#define RPC_READ_BUFFER_IOC \
	_IOWR(RPC_SERVER_IOC_MAGIC, 5, rpc_pkt_user_buf_t)
#define RPC_PKT_POLL_IOC \
	_IOWR(RPC_SERVER_IOC_MAGIC, 10, rpc_pkt_avail_t)
#define RPC_PKT_DEREGISTER_DATA_IND_IOC \
	_IOWR(RPC_SERVER_IOC_MAGIC, 11, rpc_pkt_dereg_ind_t)

static void hexdump(const unsigned char *p, unsigned int len)
{
	unsigned int i, j;
	for (i = 0; i < len; i += 16) {
		printf("%06x  ", i);
		for (j = 0; j < 16 && i + j < len; j++)
			printf("%02x ", p[i + j]);
		for (; j < 16; j++)
			printf("   ");
		printf(" |");
		for (j = 0; j < 16 && i + j < len; j++) {
			unsigned char c = p[i + j];
			printf("%c", (c >= 32 && c < 127) ? c : '.');
		}
		printf("|\n");
	}
	fflush(stdout);
}

int main(int argc, char **argv)
{
	int secs = argc > 1 ? atoi(argv[1]) : 30;
	int clientId = argc > 2 ? atoi(argv[2]) : 210;
	int iface = argc > 3 ? atoi(argv[3]) : 0;
	int fd, npkt = 0;
	time_t end;
	unsigned char *buf;
	size_t buflen = 65536;

	printf("sizes: reg=%zu dereg=%zu avail=%zu rx=%zu user=%zu free=%zu\n",
	       sizeof(rpc_pkt_reg_ind_t), sizeof(rpc_pkt_dereg_ind_t),
	       sizeof(rpc_pkt_avail_t), sizeof(rpc_pkt_rx_buf_t),
	       sizeof(rpc_pkt_user_buf_t), sizeof(rpc_pkt_free_buf_t));
	printf("expect: reg=20 dereg=8 avail=12 rx=40 user=28 free=12\n");

	fd = open("/dev/bcm_irpc", O_RDWR);
	if (fd < 0) {
		perror("open /dev/bcm_irpc");
		return 1;
	}

	{
		rpc_pkt_reg_ind_t reg;
		memset(&reg, 0, sizeof(reg));
		reg.rpcClientID = (uint8_t)clientId;
		reg.interfaceType = iface;
		if (ioctl(fd, RPC_PKT_REGISTER_DATA_IND_IOC, &reg) < 0) {
			perror("REGISTER_DATA_IND");
			return 1;
		}
	}
	printf("registered client %d packet-interface %d\n", clientId, iface);
	fflush(stdout);

	buf = malloc(buflen);
	if (!buf) {
		perror("malloc");
		return 1;
	}

	end = time(NULL) + secs;
	while (time(NULL) < end) {
		rpc_pkt_avail_t av;
		memset(&av, 0, sizeof(av));
		av.clientId = (uint8_t)clientId;
		av.waitTime = 1000;
		if (ioctl(fd, RPC_PKT_POLL_IOC, &av) < 0) {
			perror("POLL");
			break;
		}
		if (av.isEmpty) {
			putchar('.');
			fflush(stdout);
			continue;
		}
		{
			rpc_pkt_rx_buf_t rx;
			rpc_pkt_free_buf_t fr;

			memset(&rx, 0, sizeof(rx));
			rx.clientId = (uint8_t)clientId;
			if (ioctl(fd, RPC_RX_BUFFER_IOC, &rx) < 0) {
				perror("RX_BUFFER");
				continue;
			}
			printf("\nPKT type=%d iface=%d channel=%d len=%u handle=%p event=%d\n",
			       rx.type, rx.interfaceType, rx.channel, rx.len,
			       rx.dataBufHandle, rx.event);
			if (rx.type == 0 && rx.len > 0) {
				unsigned int len = rx.len;
				rpc_pkt_user_buf_t ub;
				if (len > buflen)
					len = buflen;
				memset(&ub, 0, sizeof(ub));
				ub.clientId = (uint8_t)clientId;
				ub.userBuf = buf;
				ub.userBufLen = len;
				ub.dataBufHandle = rx.dataBufHandle;
				if (ioctl(fd, RPC_READ_BUFFER_IOC, &ub) == 0)
					hexdump(buf, len);
				else
					perror("READ_BUFFER");
			}
			memset(&fr, 0, sizeof(fr));
			fr.dataBufHandle = rx.dataBufHandle;
			fr.clientId = (uint8_t)clientId;
			if (ioctl(fd, RPC_PKT_FREE_BUFFER_IOC, &fr) < 0)
				perror("FREE_BUFFER");
			npkt++;
		}
	}

	{
		rpc_pkt_dereg_ind_t de;
		memset(&de, 0, sizeof(de));
		de.rpcClientID = (uint8_t)clientId;
		de.interfaceType = iface;
		ioctl(fd, RPC_PKT_DEREGISTER_DATA_IND_IOC, &de);
	}

	printf("\ndone packets=%d\n", npkt);
	close(fd);
	free(buf);
	return 0;
}
