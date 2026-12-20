import sys, wave, numpy as np
def load(p):
    w=wave.open(p); n=w.getnframes(); d=np.frombuffer(w.readframes(n),dtype='<i2').reshape(-1,w.getnchannels()).astype(float)/32768
    return d, w.getframerate()
def bp(x,fs,lo,hi):
    X=np.fft.rfft(x); f=np.fft.rfftfreq(len(x),1/fs); X[(f<lo)|(f>hi)]=0; return np.fft.irfft(X,len(x))
def db(x): return 20*np.log10(np.sqrt(np.mean(x**2))+1e-12)
def main():
    for p in sys.argv[1:]:
        d,fs=load(p); 
        seg=d[int(0.2*fs):]
        zeros=[np.mean(seg[:,c]==0) for c in range(2)]
        out=[p.split('/')[-1]]
        out.append("full %.1f/%.1f zero%% %.0f/%.0f"%(db(seg[:,0]),db(seg[:,1]),100*zeros[0],100*zeros[1]))
        for lo,hi in [(100,300),(300,1000),(1000,4000),(4000,16000)]:
            a=bp(seg[:,0],fs,lo,hi); b=bp(seg[:,1],fs,lo,hi)
            c=np.dot(a,b)/np.sqrt(np.dot(a,a)*np.dot(b,b)+1e-30)
            out.append("%d-%d: %.1f/%.1f r=%.3f"%(lo,hi,db(a),db(b),c))
        # lag via GCC on 300-8000
        a=bp(seg[:,0],fs,200,8000); b=bp(seg[:,1],fs,200,8000)
        n=len(a); A=np.fft.rfft(a,2*n); B=np.fft.rfft(b,2*n); R=A*np.conj(B); 
        cc=np.fft.irfft(R/ (np.abs(R)+1e-20),2*n); cc=np.concatenate([cc[-20:],cc[:21]]); lag=np.argmax(cc)-20
        out.append("phat lag %d smp peak %.2f"%(lag,cc.max()))
        print(" | ".join(out))
        if len(sys.argv)>1 and 'sp_' in p:
            # time profile 300-3400 in 0.5s windows
            a=bp(d[:,0],fs,300,3400); b=bp(d[:,1],fs,300,3400); w=fs//2
            print("   t-profile ch0:", " ".join("%.0f"%db(a[i:i+w]) for i in range(0,len(a)-w,w)))
            print("   t-profile ch1:", " ".join("%.0f"%db(b[i:i+w]) for i in range(0,len(b)-w,w)))
    
if __name__=='__main__': main()