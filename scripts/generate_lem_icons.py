from PIL import Image, ImageDraw, ImageFilter, ImageFont
import math, os
S=1024
OUT=os.path.expanduser('~/workspace/theos-linux/messenger-plus-lem/resources/logo')
PRE=os.path.expanduser('~/workspace/your_files/messenger-plus-lem/lem-icons')
os.makedirs(OUT,exist_ok=True); os.makedirs(PRE,exist_ok=True)

def lerp(a,b,t): return tuple(int(a[i]+(b[i]-a[i])*t) for i in range(3))
def grad(stops, diag=True):
    im=Image.new('RGB',(S,S)); px=im.load()
    # faster via small then resize
    small=Image.new('RGB',(256,256)); sp=small.load()
    for y in range(256):
        for x in range(256):
            t=((x+y)/510 if diag else y/255)
            # find segment
            for i in range(len(stops)-1):
                if stops[i][0]<=t<=stops[i+1][0]:
                    u=(t-stops[i][0])/max(1e-6,stops[i+1][0]-stops[i][0]); c=lerp(stops[i][1],stops[i+1][1],u); break
            else: c=stops[-1][1]
            sp[x,y]=c
    return small.resize((S,S),Image.BILINEAR)

def bubble_mask(scale=1.0, cx=512, cy=500):
    m=Image.new('L',(S,S),0); d=ImageDraw.Draw(m)
    w,h=620*scale,560*scale
    d.ellipse([cx-w/2,cy-h/2,cx+w/2,cy+h/2],fill=255)
    # tail bottom-left
    d.polygon([(cx-210*scale,cy+205*scale),(cx-285*scale,cy+360*scale),(cx-55*scale,cy+255*scale)],fill=255)
    return m

def bolt(d,cx=512,cy=500,scale=1.0,fill=(255,255,255,255)):
    pts=[(cx+55*scale,cy-190*scale),(cx-125*scale,cy+35*scale),(cx-15*scale,cy+35*scale),(cx-70*scale,cy+205*scale),(cx+140*scale,cy-45*scale),(cx+25*scale,cy-45*scale)]
    d.polygon(pts,fill=fill)

def ring(base, colors, width=34, glow=False):
    mask=bubble_mask(1.0)
    inner=bubble_mask(1.0-width/300)
    # ring = mask - inner shifted? approximate by drawing gradient through mask then dark inner
    g=grad([(i/(len(colors)-1),c) for i,c in enumerate(colors)]).convert('RGBA')
    if glow:
        gl=Image.new('RGBA',(S,S),(0,0,0,0)); gl.paste(g,(0,0),mask); gl=gl.filter(ImageFilter.GaussianBlur(28)); base.alpha_composite(gl)
    base.paste(g,(0,0),mask)
    # inner fill: sample center bg? caller supplies via overlay later; use translucent dark
    return inner

variants=[
 ('lem_glass','LEM Glass',[(0,(8,12,38)),(1,(22,10,52))],'ring',[(255,45,120),(255,170,0),(60,230,140),(0,190,255),(150,80,255)],(16,18,48,235)),
 ('lem_material','LEM Material',[(0,(230,222,255)),(1,(206,189,255))],'solid',[(103,80,164),(103,80,164)],None),
 ('lem_neon','LEM Neon',[(0,(2,2,10)),(1,(18,2,28))],'ring',[(255,0,170),(0,240,255)],(5,5,18,240)),
 ('lem_ice','LEM Ice',[(0,(225,246,255)),(1,(165,220,255))],'solid',[(0,110,230),(0,190,255)],None),
 ('lem_sunset','LEM Sunset',[(0,(255,94,58)),(.55,(255,45,120)),(1,(124,58,237))],'white',None,None),
 ('lem_gold','LEM Gold',[(0,(12,10,6)),(1,(38,28,8))],'ring',[(255,214,90),(184,134,11),(255,240,180)],(18,14,6,240)),
]
masters={}
for slug,title,bg,kind,colors,innerfill in variants:
    base=grad(bg).convert('RGBA')
    # subtle circles
    ov=Image.new('RGBA',(S,S),(0,0,0,0)); d=ImageDraw.Draw(ov)
    d.ellipse([-220,-260,420,380],fill=(255,255,255,28)); d.ellipse([650,620,1250,1220],fill=(255,255,255,20))
    base.alpha_composite(ov)
    mask=bubble_mask()
    if kind=='ring':
        inner=ring(base,colors,width=38,glow=(slug in('lem_neon','lem_glass')))
        fill=Image.new('RGBA',(S,S),innerfill); base.paste(fill,(0,0),inner)
        d=ImageDraw.Draw(base); bolt(d,fill=(255,255,255,255))
    elif kind=='solid':
        g=grad([(0,colors[0]),(1,colors[1])]).convert('RGBA'); base.paste(g,(0,0),mask)
        # glass highlight
        hl=Image.new('RGBA',(S,S),(0,0,0,0)); hd=ImageDraw.Draw(hl); hd.ellipse([250,190,760,430],fill=(255,255,255,55)); hl=hl.filter(ImageFilter.GaussianBlur(35))
        tmp=Image.new('RGBA',(S,S),(0,0,0,0)); tmp.paste(hl,(0,0),mask); base.alpha_composite(tmp)
        d=ImageDraw.Draw(base); bolt(d)
    else:
        white=Image.new('RGBA',(S,S),(255,255,255,255)); base.paste(white,(0,0),mask)
        # bolt in sunset gradient via mask
        bm=Image.new('L',(S,S),0); bd=ImageDraw.Draw(bm); bolt(bd,fill=255)
        g=grad([(0,(255,94,58)),(1,(124,58,237))]).convert('RGBA'); base.paste(g,(0,0),bm)
    masters[slug]=(title,base.copy())
    base.convert('RGB').save(f'{PRE}/{slug}-1024.png')
    for suffix,size in [('@2x',120),('@3x',180),('-iPad@2x',152),('-iPadPro@2x',167)]:
        base.convert('RGB').resize((size,size),Image.LANCZOS).save(f'{OUT}/msgplus_{slug}{suffix}.png')
print('icons',list(masters))
# Demo sheet labelled mock
W,H=1400,1050
sheet=Image.new('RGB',(W,H),(10,10,16)); d=ImageDraw.Draw(sheet)
try:
    ftitle=ImageFont.truetype('/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf',54)
    fsub=ImageFont.truetype('/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',30)
    flab=ImageFont.truetype('/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf',34)
except: ftitle=fsub=flab=ImageFont.load_default()
d.text((60,45),'Logo LEM cho Messenger',font=ftitle,fill=(255,255,255))
d.text((60,115),'Demo minh họa — chưa phải ảnh chụp máy thật • chọn 1 mẫu anh thích',font=fsub,fill=(180,180,195))
items=list(masters.items())
for i,(slug,(title,im)) in enumerate(items):
    col,row=i%3,i//3; x=70+col*450; y=185+row*420
    icon=im.resize((300,300),Image.LANCZOS)
    # rounded mask
    m=Image.new('L',(300,300),0); ImageDraw.Draw(m).rounded_rectangle([0,0,300,300],radius=68,fill=255)
    sheet.paste(icon,(x,y),m)
    d.text((x+150,y+320),title,font=flab,fill=(255,255,255),anchor='ma')
sheet.save(os.path.expanduser('~/workspace/your_files/messenger-plus-lem/lem-logo-options-demo.png'))
