import sys, numpy as np
from ana import load, bp, db
d,fs=load(sys.argv[1]); t0,t1=float(sys.argv[2]),float(sys.argv[3])
a=bp(d[:,0],fs,300,3000)[int(t0*fs):int(t1*fs)]; b=bp(d[:,1],fs,300,3000)[int(t0*fs):int(t1*fs)]
L=400; n=len(a); A=np.fft.rfft(a,2*n); B=np.fft.rfft(b,2*n)
cc=np.fft.irfft(A*np.conj(B),2*n)/np.sqrt(np.dot(a,a)*np.dot(b,b)); c=np.concatenate([cc[-L:],cc[:L+1]]); lags=np.arange(-L,L+1)
for k in np.argsort(-np.abs(c))[:5]: print("lag ch0-ch1 %d smp (%.2f ms): %.3f"%(lags[k],lags[k]/fs*1000,c[k]))
# envelope onset
for ch,x in (("ch0",a),("ch1",b)):
    e=np.convolve(x**2,np.ones(240)/240,'same'); 
    print(ch, "level speech %.1f"%db(x))
