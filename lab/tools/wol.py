import socket,sys
mac=bytes.fromhex(sys.argv[1].replace(':','')); pkt=b'\xff'*6+mac*16
s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); s.setsockopt(socket.SOL_SOCKET,socket.SO_BROADCAST,1)
for port in (9,7): s.sendto(pkt,('192.168.50.255',port)); s.sendto(pkt,('192.168.50.84',port))
print('sent')
