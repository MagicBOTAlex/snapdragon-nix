import sys,re,subprocess,glob,os
src,cfgf=sys.argv[1],sys.argv[2]
cfg={}
for l in open(cfgf):
    m=re.match(r'CONFIG_(\w+)=(.*)',l)
    if m: cfg[m.group(1)]=m.group(2)
def parse(files):
    out={}
    for f in files:
        cur=None
        for l in open(f,errors='replace'):
            m=re.match(r'\s*(?:menu)?config\s+(\w+)',l)
            if m: cur=m.group(1); out.setdefault(cur,{'type':'','dep':'','title':'','file':f[len(src)+1:]}); continue
            if cur:
                s=l.strip()
                m=re.match(r'(tristate|bool)\s*(?:"(.*)")?',s)
                if m: out[cur]['type']=m.group(1); out[cur]['title']=m.group(2) or ''
                if s.startswith('depends on'): out[cur]['dep']+=' '+s[10:]
                if re.match(r'(endmenu|endif|menu |if |choice|endchoice|source)',s): cur=None
    return out
USBDEP=re.compile(r'\b(USB\w*|HID\w*|USB_HID)\b')
def family(name,files,keep_name=None,keep_extra=(),usb_keep=True,want=('m',)):
    syms=parse(files); res=[];kept=[]
    for k,v in sorted(syms.items()):
        if v['type']!='tristate' or not v['title'] or cfg.get(k) not in want: continue
        if k in keep_extra or (keep_name and re.search(keep_name,k)) or (usb_keep and USBDEP.search(v['dep']+' '+v['title'])):
            kept.append(k); continue
        res.append((k,v['title']))
    return name,res,kept
S=lambda *p: [f for pat in p for f in glob.glob(os.path.join(src,pat))]
fams=[]
iiodirs=['accel','adc','addac','amplifiers','cdc','chemical','dac','frequency','gyro','health','humidity','imu','imu/*','light','magnetometer','orientation','position','potentiometer','potentiostat','pressure','proximity','resolver','temperature','common/*']
fams.append(family('IIO sensor/ADC/DAC chips (non-Qualcomm)',S(*[f'drivers/iio/{d}/Kconfig' for d in iiodirs]),keep_name=r'QCOM|SPMI|HID_SENSOR'))
fams.append(family('third-party HWMON chips',S('drivers/hwmon/Kconfig','drivers/hwmon/occ/Kconfig','drivers/hwmon/peci/Kconfig'),
   keep_name=r'QCOM|SCMI|SCPI|IIO_HWMON|DRIVETEMP|PWM_FAN|ACPI',keep_extra=('SENSORS_POWERZ','SENSORS_CORSAIR_CPRO','SENSORS_CORSAIR_PSU','SENSORS_ASUS_ROG_RYUJIN')))
fams.append(family('touchscreen controllers for other boards',S('drivers/input/touchscreen/Kconfig')))
fams.append(family('legacy joysticks (gameport/serial/parport/board-specific)',S('drivers/input/joystick/Kconfig','drivers/input/joystick/iforce/Kconfig'),
   keep_name=r'XPAD|IFORCE|PXRC'))
fams.append(family('DSI/SPI display panels for other boards',S('drivers/gpu/drm/panel/Kconfig'),usb_keep=False,
   keep_name=r'^DRM_PANEL_(EDP|SIMPLE|LVDS|SAMSUNG_ATNA33XC20)$'))
# panels: only trim those whose deps mention DRM_MIPI_DSI or SPI
n,res,kept=fams[-1]
pan=parse(S('drivers/gpu/drm/panel/Kconfig'))
res2=[(k,t) for k,t in res if re.search(r'DRM_MIPI_DSI|\bSPI\b',pan[k]['dep'])]
kept+= [k for k,t in res if (k,t) not in res2]
fams[-1]=(n,res2,kept)
tiny=parse(S('drivers/gpu/drm/tiny/Kconfig'))
fams.append(('SPI-attached tiny display panels (drm/tiny)',[(k,v['title']) for k,v in sorted(tiny.items()) if v['type']=='tristate' and cfg.get(k)=='m' and re.search(r'\bSPI\b',v['dep'])],
   [k for k,v in tiny.items() if cfg.get(k)=='m' and not re.search(r'\bSPI\b',v['dep'])]))
for n,res,kept in fams:
    print(f'## {n}: trim {len(res)} keep {len(kept)}',file=sys.stderr)
    print('  KEEP:',' '.join(sorted(kept)),file=sys.stderr)
import json
json.dump([(n,res,kept) for n,res,kept in fams],open('fams.json','w'))
