# Builds the speaker->ear filters: KEMAR HRTFs, diffuse-field equalised, flat bass, min-phase + ITD.
import h5py,numpy as np,sys
from scipy.io import wavfile
from scipy.signal import fftconvolve
SOFA='/usr/share/libmysofa/MIT_KEMAR_normal_pinna.sofa'
f=h5py.File(SOFA);ir=f['Data.IR'][:];p=f['SourcePosition'][:];fs0=f['Data.SamplingRate'][0]
fs=48000;N=8192;fr=np.fft.rfftfreq(N,1/fs)
def mag(h): # response of a 44.1k IR sampled on the 48k grid
    M=32768;return np.interp(fr,np.fft.rfftfreq(M,1/fs0),np.abs(np.fft.rfft(h,M)))
def smooth(m,o=1/6): # fractional-octave power smoothing
    c=np.concatenate([[0],np.cumsum(m**2)]);i=np.arange(len(m));lo=np.maximum((i*2**(-o/2)).astype(int),0);hi=np.minimum((i*2**(o/2)).astype(int)+1,len(m));return np.sqrt((c[hi]-c[lo])/(hi-lo))
w=np.cos(np.radians(p[:,1])).clip(.02);P=0
for i in range(len(p)): P=P+w[i]*(mag(ir[i,0])**2+mag(ir[i,1])**2)/2
df=smooth(np.sqrt(P/w.sum()),1/3)
def minphase(m,n=1024):
    full=np.concatenate([m,m[-2:0:-1]]).clip(1e-5);c=np.fft.ifft(np.log(full)).real
    c[1:N//2]*=2;c[N//2+1:]=0;h=np.fft.ifft(np.exp(np.fft.fft(c))).real[:n];h[-256:]*=np.hanning(512)[256:];return h
def pick(a): return np.argmin((((p[:,0]-a+180)%360)-180)**2+p[:,1]**2)
def onset(h):
    M=16;u=np.fft.irfft(np.fft.rfft(h),len(h)*M);u=abs(u);return np.argmax(u>.15*u.max())/M/fs0
x=np.clip((np.log2(fr.clip(1))-np.log2(120))/(np.log2(300)-np.log2(120)),0,1)
top=np.clip((20000-fr)/4000,0,1)
def pair(a):
    i=pick(a);t=[onset(ir[i,e]) for e in(0,1)];out=[]
    for e in(0,1):
        m=smooth(mag(ir[i,e]),1/12)/df
        ld=x*np.log(m.clip(.02,4)) # fade to 0 dB below ~120 Hz
        ld=np.where(fr>16000,ld[np.argmin(abs(fr-16000))],ld)
        h=minphase(np.exp(ld));d=(t[e]-min(t)+.0003)*fs
        k=np.fft.rfftfreq(2048,1/fs);H=np.fft.rfft(h,2048)*np.exp(-2j*np.pi*k*d/fs);out.append(np.fft.irfft(H,2048)[:1280])
    return out,(t[1]-t[0])*1e6
ANG=dict(FL=30,FC=0,SL=95,RL=145);ch={}
for n,a in ANG.items():
    (l,r),itd=pair(a);print(n,a,'ITD us',round(itd))
    if n=='FC': l=r=(l+r)/2
    ch[n+'_L'],ch[n+'_R']=l,r
    if n!='FC': ch[n[0]+'R_L'],ch[n[0]+'R_R']=r,l
ORDER=['FL','FR','FC','RL','RR','SL','SR'] # 2 channels each, L ear then R ear
G=dict(F=float(sys.argv[1]),C=float(sys.argv[2]),S=float(sys.argv[3]),R=float(sys.argv[4]))
H={s:[ch[s+'_L']*G['C' if s=='FC' else s[0]],ch[s+'_R']*G['C' if s=='FC' else s[0]]] for s in ORDER}
wavfile.write('binaural-kemar.wav',fs,np.stack([h for s in ORDER for h in H[s]],1).astype('<f4'))
