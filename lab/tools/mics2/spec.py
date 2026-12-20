import sys, numpy as np
from ana import load
for p in sys.argv[1:]:
    d,fs=load(p); d=d[int(0.3*fs):]
    for c in range(2):
        x=d[:,c]; nper=4096; w=np.hanning(nper); P=np.zeros(nper//2+1); k=0
        for i in range(0,len(x)-nper,nper//2): P+=np.abs(np.fft.rfft(x[i:i+nper]*w))**2; k+=1
        P/=k; f=np.fft.rfftfreq(nper,1/fs)
        bands=[63,125,250,500,1000,2000,4000,8000,12000,16000,20000]
        out=[]
        for b in bands:
            m=(f>b/1.41)&(f<b*1.41); out.append("%5.0f"%(10*np.log10(P[m].mean()+1e-30)))
        print(p,c," ".join(out))
print("bands", "63 125 250 500 1k 2k 4k 8k 12k 16k 20k")
