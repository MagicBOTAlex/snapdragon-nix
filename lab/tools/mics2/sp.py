import sys, wave, numpy as np
from ana import load, bp, db
s,fs0=load('say.wav'); s=s[:,0]
# resample 22050->48000 via FFT
n=int(len(s)*48000/fs0); S=np.fft.rfft(s); S2=np.zeros(n//2+1,complex); S2[:len(S)]=S; s48=np.fft.irfft(S2,n)*n/len(s)
for p in sys.argv[1:]:
    d,fs=load(p); print(p)
    ref=bp(s48,fs,300,6000)
    for c in range(d.shape[1]):
        x=bp(d[:,c],fs,300,6000)
        N=len(x)+len(ref); X=np.fft.rfft(x,N); R=np.fft.rfft(ref,N); cc=np.fft.irfft(X*np.conj(R),N)
        k=np.argmax(np.abs(cc[:len(x)])); 
        # gain estimate: projection
        seg=x[k:k+len(ref)]; g=np.dot(seg,ref[:len(seg)])/np.dot(ref[:len(seg)],ref[:len(seg)])
        resid=seg-g*ref[:len(seg)]
        print("  ch%d: offset %.4f s (%d smp) speech-comp %.1f dBFS, residual %.1f dBFS, norm-corr %.3f"%(c,k/fs,k,db(g*ref[:len(seg)]),db(resid),np.dot(seg,ref[:len(seg)])/np.sqrt(np.dot(seg,seg)*np.dot(ref[:len(seg)],ref[:len(seg)]))))
