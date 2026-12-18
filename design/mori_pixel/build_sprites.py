"""Hand pixelled Mori. Row numbers run down, columns run right from zero."""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent
PAL = dict(k='502539', o='FFAB45', r='DA682F', c='FFF0C5', s='F4BE80',
           p='FFAC94', b='EA7466', w='FFFEF5', e='301827', a='89DEFF', d='3976AA')
STATES = ('calm','puffed','bursting','asleep')

NN = Image.Resampling.NEAREST

def blank(n=32):
    return ['.'*n for _ in range(n)]

def put(g,x,y,rows):
    for j,row in enumerate(rows.split(),y):
        for i,t in enumerate(row,x):
            if t != '-':
                assert 0 <= i < len(g) and 0 <= j < len(g)
                g[j] = g[j][:i]+t+g[j][i+1:]

def lines(g,y,rows):
    for j,line in enumerate(rows.strip().splitlines(),y):
        x,row = line.split()
        put(g,int(x),j,row)

def rim(g):
    out = g.copy()
    for y,row in enumerate(g):
        for x,t in enumerate(row):
            if t == '.':
                continue
            for i,j in ((x-1,y),(x+1,y),(x,y-1),(x,y+1)):
                if g[j][i]=='.':
                    put(out,i,j,'k')
    return out

def render(g):
    im = Image.new('RGBA',(len(g),len(g)))
    im.putdata([tuple(bytes.fromhex(PAL[t]+'FF')) if t!='.' else (0,0,0,0)
                for row in g for t in row])
    return im

def save(im,path):
    path.parent.mkdir(exist_ok=True)
    im.save(path)

def tray(state):
    g=blank(16)
    # Grow each cheek one pixel per step, mirrored across the nose.
    top=['---oo','--oppo','--oppooo','---oooww']
    halves={
        'calm':['---oocow','---oeecw','---ceecw','---cppcb','---cckck','----cckk','-----ssc'],
        'puffed':['---oocow','--ooeecw','--cceecw','--cppccb','--pbpkck','--cccckk','--sccccc','---sssss'],
        'bursting':['--ooeeow','-cooccew','-ccceecc','-cpppccb','-pbppkck','-ppccckk','-scccccc','-ssccccc','---sssss'],
    }
    if state=='asleep':
        return sleep_tray()
    for y,h in enumerate(top+halves[state],2):
        h=h.ljust(8,'-')
        put(g,0,y,h+h[::-1])
    return render(rim(g))

def sleep_tray():
    g=blank(16)
    lines(g,2,"""
3 oo------oo
2 oppo----oppo
2 oppooooooppo
3 ooowwwwooo
3 oooowwoooo
2 ooeecwcceeoo
2 oceecwcceeco
2 cppccbbccppc
2 cppcckkccppc
3 cccccccccc
4 sccccccs
6 ssss
""")
    put(g,5,10,'cckkcc cckkcc')
    put(g,3,7,'ccccwwcccc eeccwwccee')
    put(g,10,2,'.... .... .... ...')
    g=rim(['.'*16]+g[:-1])
    put(g,12,0,'kkkk --k -k kkkk')
    return render(g)

def app():
    g=blank()
    # Draw the left half, including the two centre columns by reflection.
    lines(g,5,"""
7 oooo
6 oooooo
5 ooppkoo
5 oppppkoooow
5 opppbooooow
5 rbbooooooww
6 roooooooww
6 ooooooooww
6 oooeeeooow
5 ooooeweoooc
5 oooceeecccc
4 ooccceeecccc
4 ccccccccccbb
3 ccpppppcccccb
3 cppbppbpcccck
3 cppbppbpckcck
3 ccpppppccckkc
3 scccccccccccc
4 sccccccccccc
4 sscccccccccc
5 ssccccccccc
7 ssscccrrc
10 ssssss
""")
    face=rim([r[:16]+r[:16][::-1] for r in g])
    tile=blank()
    for y in range(32):
        inset=(6,4,3,2,1,1)[min(y,31-y)] if min(y,31-y)<6 else 0
        put(tile,inset,y,('o' if y>=28 else 's' if y>=24 else 'c')*(32-2*inset))
        put(tile,0,y,face[y].replace('.','-'))
    return render(tile)

def ico(path,im,sizes):
    # Pillow's ICO writer filters smaller sizes. Embed exact NN PNGs instead.
    from io import BytesIO
    from struct import pack
    header=pack('<HHH',0,1,len(sizes))
    data=b''
    for n in sizes:
        buf=BytesIO()
        im.resize((n,n),NN).save(buf,'PNG')
        png=buf.getvalue()
        header+=pack('<BBBBHHII',n%256,n%256,0,0,1,32,len(png),6+16*len(sizes)+len(data))
        data+=png
    path.write_bytes(header+data)

def icons():
    for state in STATES:
        icon=tray(state)
        stem=ROOT/'tray'/f'tray_{state}'
        save(icon,stem.with_suffix('.png'))
        save(icon.resize((256,256),NN),stem.with_name(stem.name+'_x16.png'))
        ico(stem.with_suffix('.ico'),icon,(16,24,32,48))
    icon=app()
    save(icon,ROOT/'app_icon_32.png')
    save(icon.resize((1024,1024),NN),ROOT/'app_icon_1024.png')
    ico(ROOT/'app_icon.ico',icon,(16,32,48,256))



import json

# A drawing is a sparse set of coloured cells in rest coordinates.
def art(x, y, rows):
    return {(i, j): c for j, row in enumerate(rows.split(), y)
            for i, c in enumerate(row, x) if c != '-'}

def offset(layer, dx, dy):
    return {(x+dx,y+dy): c for (x,y),c in layer.items()}

L = {}
hip = art(2,23, """
-rooooccccccccs
-rroocccccccccs
ckrrscccccccccs
skssccccccccccs
--rssccccccccss
""")
L['body'] = {
    'rest':hip | art(3,13,"""
----oooooooooo
----ooooccccccc
---oooccccccccc
---oooccccccccc
---oooccccccccc
---oooccccccccc
--oooooccccccccs
-oooooocccccccss
-ooooooccccccss
roooooccccccccs
"""),
    'down':hip | art(2,14,"""
-----ooooccccccc
----oooocccccccc
----ooocccccccccc
----ooocccccccccc
---oooocccccccccc
--ooooooccccccccss
-ooooooocccccccss
-roooooccccccccss
-roooooccccccccs
"""),
    'tall':hip | art(3,12,"""
-----ooooooooo
----oooooooooo
----ooooccccccc
---oooccccccccc
---oooccccccccc
---oooccccccccc
--ooooocccccccc
-oooooocccccccs
-ooooooccccccss
rooooocccccccss
rooooocccccccs
"""),
}
L['body']['mid']=L['body']['rest'] | art(4,18,'-o o') | art(18,20,'s')
L['body']['full']=L['body']['tall'] | art(18,19,'cs cs s')
L['body']['reach']=L['body']['tall'] | art(17,17,'cc ccc ccc cc c')
L['ear_near']={
    'rest':art(6,4,'--oooo -oooooo ooppkkro opppppko opppppbk rppppbo -rbbboo --rrro'),
    'back':art(5,4,'--oooo -oooooo ooppkkro opppppko -opppppbk -rppppbo --rbbboo ---rrro'),
    'front':art(6,4,'---oooo --oooooo -ooppkkro -opppppko opppppbk rppppbo -rbbboo --rrro'),
}
L['ear_far']={
    'rest':art(16,4,'--ooo -ooppb ookppp rroopp -roorr'),
    'back':art(15,4,'--ooo -ooppb -ookppp -rroopp --roorr'),
    'front':art(16,4,'---ooo --ooppb -ookppp rroopp -roorr'),
}
L['head']={
    'rest':art(7,7,"""
--ooooorrrr
-oooooooooooo
-oooooooooooroo
-ooooooooooooco
-oooooooooooooco
-ooooooooooooocc
ooooooooooooocccc
ooooccccccccccccbb
--ccccccccccccccbc
--ccccccccccccckc
---ccccccccckcckc
----ccccccccckkc
------ccccccss
"""),
    'up':art(7,7,"""
--oooooorrr
-ooooooooooooo
-ooooooooooooo
ooooooooooooocc
oooooooooooocccbb
oooooooooooocccbc
oooocccccccccckc
--cccccccccckckc
--cccccccccckkc
---cccccccccccc
----cccccccccc
-----ccccccccs
------cccccss
"""),
}
L['stripe']={'rest':art(14,8,'wwww -wwww ---www -----ww ------ww'),
             'up':art(13,8,'wwww --wwww ----ooww')}
L['eye']={k:art(17,12,v) for k,v in {
    'open':'eee eee eee eee','half':'--- eee eee',
    'closed':'--- ee --ee','up':'eee eee eee eee','happy':'-ee e--e'}.items()}
L['glint']={'open':art(18,13,'w'),'up':art(18,12,'w'),
            'shine':art(18,13,'ww'),'upshine':art(18,13,'w'),'none':{}}
L['cheek']={
    'calm':art(9,16,'cccpppccc cccpppccc cccccccccc -ccccccccss'),
    'puffed':art(7,15,"""
------------------cc
sccccccccc-------ccccc
scccppbppccc-----cccccc
sccppbppbpccc---ccccccc
sccpppppcccccccccccccc
-scccccccccccccccccccs
--scccccccccccccccccs
---rrssccccccccccccss
-------rrssccccccss
-----------rrssss
"""),
    'bursting':art(3,15,"""
---ooccccccccc----------c
--oscccccccccc----------cc
-oscccccccccccc--------cccc
oscccccppbpppccc-----ccccccc
scccccppbppbppcccccccccccccc
scccccppbppbppcccccccccccccc
sccccccppppppccccccccccccccs
oscccccccccccccccccccccccccs
roscccccccccccccccccccccccs
-roossscccccccccccccccccss
------rrssscccccccccccss
-----------rrsssssss
""")}
L['forepaw']={
    'rest':art(15,22,'kppp kpppb -kbb'),
    'pair':art(14,19,'-kk--kk kppbkppb kpppkpppb -kbb-kbb')}
L['hind_near']={'rest':art(0,28,'pppp ppppb'),'heel':art(-2,28,'-ppppp ppppppb'),'lift':art(0,27,'-ppp ppppb')}
L['hind_far']={'rest':art(0,28,'bbbb bbbbb'),'heel':art(-2,28,'-bbbbb bbbbbbb'),'lift':art(0,27,'-bbb bbbbb')}

# Curled body: the back and tucked feet have independent outlines.
curl=art(2,18,"""
--oooooooroooooooo
--oooooooroooooooo
-rooooooookooooooo
-rooooooccrooooooo
-rooocccckooooooo
-rooccccckooooooo
-rsccccccrkoooooo
-rsccccccckoooooo
skrccccccckooooooo
sksscccccccksscccccccccs
-ssrssccccccckkssccsskk
----ssssssccccksccccc
""")
for key,rows in {
    'low':'-----oooo ---ooooooooo --ooooooooooo -ooooooooooooo',
    'half':'----oooooo --oooooooooo -oooooooooooo oooooooooooooo',
    'high':'-----oooo ---ooooooooo --ooooooooooo -ooooooooooooo oooooooooooooo'
}.items():
    L['body'][key]=curl | art(4,18-len(rows.split()),rows)
L['head']['sleep']=art(11,16,"""
----ooooooooo
---ooooooooooo
-ooooooooooooo
-oooooooooooooo
-ooooooooooooooo
-ooooooooooooooc
-ooooooccccccwcc
-occccccccccccccb
--cccccccccccccbb
--cccccccccckcckc
--ccccccccccckkcc
---kssccccccccs
""")
L['ear_near']['sleep']=art(11,13,'---oooo --ookkroo -ookppkro -okpppko okpppbo -rbbo -ro')
L['ear_far']['sleep']=art(21,15,'-ooo -oppp okppp -oppp -ooo')
L['eye']['sleep']=art(18,21,'ee --eee')
L['stripe']['sleep']=art(21,17,'ww -www --www ---www ----ww')
L['cheek']['sleep']=art(15,24,'cpppc cpppc')
L['hind_near']['sleep']=art(12,28,'pp pppb')
L['hind_far']['sleep']=art(23,29,'kppb')
L['forepaw']['sleep']=art(18,29,'ppppb')
DROP=art(0,0,'--d -dad -dad dwaad daaad -ddd')
ZS=[art(0,0,s) for s in ('kkk -k kkk','kkkk --k -k kkkk','kkkkk ---k --k -k kkkkk')]


def pose(ms, body='rest', head=(0,0), ear='rest', ey=0, eye='open',
         paw=(0,0), cheek=(0,0), feet=(6,16), lifts=(False,False),
         up=False, pair=False, near=None, tip=0, ex=0, shine=False, edits=None,
         drop=0, sleep=None, kick=0):
    x,y=head
    skull='up' if up else 'rest'
    if up:
        eye='up'
    light=(('upshine' if up else 'shine') if shine else eye) if eye in ('open','up') else 'none'
    parts=dict(ear_far=(ear,ex,tip), hind_far=('lift' if lifts[1] else 'rest',feet[1],0),
               body=(body,0,0),forepaw=('pair' if pair else 'rest',*paw),
               head=(skull,x,y),cheek=('rest',*cheek),ear_near=(near or ear,ex,tip),
               hind_near=('lift' if lifts[0] else 'rest',feet[0],0),
               stripe=(skull,x,y),eye=(eye,-int(up),ey),glint=(light,-int(up),ey))
    if near is not None:
        parts['ear_far']=('rest',0,0)
    if sleep is not None:
        for part in parts:
            if part!='body':
                parts[part]=('none' if part=='glint' else 'sleep',
                             kick if part=='hind_near' else 0,tip if part=='ear_near' else 0)
    return dict(ms=ms, parts=parts, edits=edits or {}, drop=drop, sleep=sleep)

def clips(stage):
    if stage=='asleep':
        breath=[pose(ms,b,sleep=i,tip=t) for i,(ms,b,t) in enumerate(zip(
            [420,300,280,300,420,300,280,260],
            ['low','half','high','high','high','half','half','low'],
            [0,0,0,-1,-1,-1,0,0]))]
        return dict(sleep=breath,sleep_twitch=[
            pose(80,'low',sleep=0,tip=1),pose(100,'low',sleep=0,tip=-1),
            pose(90,'low',sleep=0,kick=-1),pose(180,'low',sleep=0)])
    weight=STATES.index(stage)
    times=[[100,90,140,100,90,140],[110,110,150,110,110,160],
           [140,120,190,140,120,190]][weight]
    walk=[]
    for i,ms in enumerate(times):
        p=i%3
        walk.append(pose(ms,['rest','down','tall'][p],
            [(0,0),(1,0),(1,1)][p],['back','rest','rest'][p],
            ey=[0,0,1][p],tip=[0,0,1][p],ex=[0,1,1][p],
            cheek=[(0,1),(0,0),(0,0)][p],
            paw=[(1,-1),(0,0),(-1,0),(-1,0),(0,0),(1,-1)][i],
            feet=[(10,16),(7,14),(9,12),(16,10),(14,7),(12,10)][i],
            lifts=(i in (1,2),i in (4,5)),drop=i//2))
    for i,foot in [(0,'hind_near'),(3,'hind_far')]:
        walk[i]['parts'][foot]=('heel',10,0)
    idle=[pose(300),pose(180,'mid'),pose(200,'full'),
          pose(280,'full',(0,-1),ey=-1,tip=-1),pose(180,'mid',(0,-1),ey=-1,tip=-1),
          pose(180,near='back',edits={(24,14):'p'})]
    blink=[pose(ms,eye=e) for ms,e in zip([60,90,60],['half','closed','half'])]
    sniff={(23,13):'b',(24,13):'b',(23,14):'b',(24,14):'c',(23,15):'c'}
    fidget=[pose(70,near='back'),pose(100,near='front'),
            pose(60,near='back'),pose(120,near='front',edits={(23,15):'p'}),
            pose(80,edits=sniff),pose(70),pose(100,edits=sniff),pose(180)]
    rise=pose(100,'mid',(0,-1),'back',ey=-1,paw=(0,-1),cheek=(0,-1))
    look=dict(head=(0,0),ear='back',ey=-2,pair=True,up=True,cheek=(0,-2))
    return dict(walk=walk,idle=idle,blink=blink,fidget=fidget,
        lookup_in=[pose(80,'down',(0,1),ey=1),rise,pose(130,'reach',tip=-1,**look)],
        lookup_hold=[pose(360,'reach',**look),pose(300,'full',shine=True,**look)],
        lookup_out=[pose(110,'mid',(0,1),'back',ey=-1,up=True,pair=True,paw=(0,1),cheek=(0,-1)),pose(180)])

LOOPS={'walk','idle','lookup_hold','sleep'}
ORDER=(0,4,1,2,5,3)
def filename(stage,clip,i):
    return f'{stage}_{clip}_{ORDER[i] if clip=="walk" else i}.png'

def rig(stage,f):
    layers={}
    asleep=stage=='asleep'
    for part,(key,x,y) in f['parts'].items():
        if not asleep:
            if part=='cheek':
                key=stage
            if stage=='bursting':
                if part in ('head','eye','glint','stripe','ear_near','ear_far'):
                    y+=1
                if part=='ear_near':
                    x+=1
                if part=='forepaw' and key=='rest':
                    x-=6
                    y+=3
            if stage=='puffed' and part=='forepaw' and key=='rest':
                x-=3
                y+=1
        if part=='forepaw' and key=='pair':
            x-=2*STATES.index(stage)
            y+=STATES.index(stage)
        layers[part]=offset(L[part][key],x,y)
    if not asleep:
        # Keep muzzle detail visible over the pouch and tuck wrists under it.
        cheek=layers['cheek']
        hx,hy=min(y for x,y in layers['head']),min(y for x,y in layers['ear_far'])
        if hx-hy>=4:
            layers['bridge']=art(13,hx-1,'oooo')
        if stage!='calm':
            # The top of the pouch joins the nose, even while its base sways.
            nose=min(y for (x,y),v in layers['head'].items() if v=='b')
            for xy in list(cheek):
                if xy[0]>=23 and xy[1]<=nose:
                    del cheek[xy]
            for row in range(nose+1,21):
                edge=max((x for x,y in cheek if y==row),default=23)
                # Convex upper edge: a straight 45-degree run made the pouch tip pointed.
                edge=min(edge,(27,29,30,30,30)[min(row-nose,5)-1] if stage=='bursting' else 24+row-nose)
                for x in range(19,31):
                    if x>edge:
                        cheek.pop((x,row),None)
                    elif (x,row) not in layers['head']:
                        cheek.setdefault((x,row),'c')
            for row in range(21,28):
                if (19,row) in cheek:
                    for x in range(16,19):
                        cheek.setdefault((x,row),'s')
        if (19,25) in cheek:
                cheek.update(art(17,26,'ss'))
        if f['parts']['body'][0] in ('mid','full','reach'):
            layers['body'].update(art(6,13,'-o o o'))
            if f['parts']['body'][0]=='full':
                layers['body'].update(art(5,13,'-o o o o o'))
        if f['parts']['head'][0]=='up':
            # Leave an orange break above the pupil.
            for xy in list(layers['stripe']):
                if xy[0] in (17,18,19) and xy[1]>=min(y for x,y in layers['eye'])-1:
                    del layers['stripe'][xy]
            layers['body'].update(art(16,17,'ccc cccc ccccc'))
            if f['parts']['body'][0]=='full':
                layers['stripe'].pop(max(layers['stripe']),None)
                layers['body'].update(art(5,12,'-o o'))
                if stage=='bursting':
                    layers['body'].update(art(4,12,'-o o o'))
        if stage=='bursting' and f['parts']['cheek'][2]==1:
            cheek.update(art(8,19,'cccccccccc -ppbppbpp -ppbppbpp --pppppp'))
        if f['parts']['body'][0]=='down':
            if stage=='calm':
                cheek.update(art(12,16,'cppp cppp'))
            else:
                cheek.update(art(10,17,'ppbpp') if stage=='puffed' else art(9,18,'ppbppbpp pbppbppbp ppbppbpp'))
        if stage=='bursting' and f['parts']['body'][0]=='down':
            cheek.update(art(3,17,'scc scc scc'))
            cheek.update(art(12,24,'rssccccccccss -rrssssssss'))
        if stage=='puffed' and f['parts']['body'][0]!='down':
            cheek.pop((29,18+f['parts']['cheek'][2]),None)
            for xy in list(cheek):
                if xy[0]>28:
                    del cheek[xy]
        for xy,c in layers['head'].items():
            if c in 'kb' and xy[1]>=10:
                cheek.pop(xy,None)
        for xy in layers['forepaw']:
            for part in ('head','cheek'):
                layers[part].pop(xy,None)
    return layers

def marks(stage,f):
    if stage=='bursting':
        return offset(DROP,0,f['drop'])
    out={}
    if stage=='asleep':
        for x,start in [(5,0),(12,2),(19,4)]:
            age=(f['sleep']+start)%8
            out.update(offset(ZS[int(age>=2)+int(age>=5)],x+age,7-age))
    return out

def compose(stage,f):
    layers=rig(stage,f)
    g=blank()
    edits=offset(f['edits'],0,int(stage=='bursting'))
    bridge=layers.pop('bridge',{})
    for layer in [bridge,*layers.values(),edits]:
        for (x,y),c in layer.items():
            put(g,x,y,c)
    g=rim(g)
    for (x,y),c in marks(stage,f).items():
        put(g,x,y,c)
    return g,layers

BG='#FFF8EC'
def backed(im):
    bg=Image.new('RGB',im.size,BG)
    bg.paste(im,mask=im)
    return bg

def gif(path,frames,loop=True):
    images,ms=zip(*frames)
    images[0].save(path,save_all=True,append_images=images[1:],duration=list(ms),
                   optimize=False,**({'loop':0} if loop else {}))

def reel(stage):
    if stage=='asleep':
        return ['sleep']*2+['sleep_twitch','sleep']
    return ['idle']*2+['blink','idle','fidget','lookup_in']+['lookup_hold']*3+['lookup_out']+['walk']*3

def onion(stage,images):
    import colorsys
    base=Image.new('RGB',(256,256),BG)
    for i,im in enumerate(images):
        tint=tuple(round(v*255) for v in colorsys.hsv_to_rgb(i/6,.95,.78))
        ink=im.getchannel('A').point(lambda a:a//6)
        # Dark internal strokes show the path of features as well as the rim.
        ink.paste(105,mask=im.getchannel('R').point(lambda r:255 if 0<r<100 else 0))
        base.paste(tint,(0,0,256,256),ink)
    save(base,ROOT/'preview'/f'onion_{stage}_walk.png')

def build():
    preview=ROOT/'preview'
    preview.mkdir(exist_ok=True)
    manifest=dict(frameSize=32,scale=8,clips={},aliases={})
    sheet=Image.new('RGB',(160+256*8,284*23),BG)
    silhouettes=Image.new('RGB',(1024,256),BG)
    draw=ImageDraw.Draw(sheet)
    row=0
    for j,stage in enumerate(STATES):
        catalog=manifest['clips'][stage]={}
        movies={}
        for clip,frames in clips(stage).items():
            loop=clip in LOOPS
            catalog[clip]=dict(loop=loop,frames=[])
            images=[]
            movie=movies[clip]=[]
            y=row*284
            for dy,label in [(110,stage),(136,clip)]:
                draw.text((10,y+dy),label,fill='#502539',font=ImageFont.load_default(21))
            for i,f in enumerate(frames):
                im=render(compose(stage,f)[0])
                big=im.resize((256,256),NN)
                name=filename(stage,clip,i)
                save(im,ROOT/'native'/name)
                save(big,ROOT/'x8'/name)
                catalog[clip]['frames'].append(dict(file=name,ms=f['ms']))
                images.append(big)
                bg=backed(big)
                movie.append((bg,f['ms']))
                x=160+i*256
                sheet.paste(bg,(x,y))
                draw.text((x+76,y+257),f"{i}   {f['ms']} ms",fill='#502539',font=ImageFont.load_default(17))
                if clip in ('idle','sleep') and i==0:
                    silhouettes.paste('#502539',(256*j,0,256*j+256,256),big.getchannel('A'))
            gif(preview/f'{stage}_{clip}.gif',movie,loop)
            if clip=='walk':
                onion(stage,images)
            row+=1
        gif(preview/f'{stage}_showreel.gif',[item for c in reel(stage) for item in movies[c]])
        cycle='sleep' if j==3 else 'walk'
        legacy=[0,2,3,5]
        gif(ROOT/f'walk_preview_{stage}.gif',[movies[cycle][i] for i in legacy])
        aliases=manifest['aliases']
        aliases[f'{stage}_idle.png']=filename(stage,'sleep' if j==3 else 'idle',0)
        if j==3:
            for i,n in enumerate(legacy):
                aliases[f'asleep_walk_{i}.png']=filename(stage,'sleep',n)
    for folder in ('native','x8'):
        path=ROOT/folder
        for alias,target in aliases.items():
            (path/alias).write_bytes((path/target).read_bytes())
        (path/'manifest.json').write_text(json.dumps(manifest,indent=2)+'\n',encoding='utf8')
    silhouettes.save(ROOT/'silhouette_sheet.png')
    sheet.save(ROOT/'contact_sheet.png')

if __name__=='__main__':
    build()
