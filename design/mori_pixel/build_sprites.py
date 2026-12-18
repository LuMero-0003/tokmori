"""Hand pixelled Mori. Row numbers run down, columns run right from zero."""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent
PAL = dict(k='502539', o='FFAB45', r='DA682F', c='FFF0C5', s='F4BE80',
           p='FFAC94', b='EA7466', w='FFFEF5', e='301827', a='89DEFF', d='3976AA')
STATES = ('calm','puffed','bursting','asleep')
POSES = ('idle','walk_0','walk_1','walk_2','walk_3')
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

BASE = blank()
lines(BASE,4,"""
21 ooo
20 ooppb
19 ookppp
12 ooooookkkkopp
11 oooooowwwwookk
10 oooooooowwwwroo
10 oooooooooowwwco
11 ooooooooooowwco
11 oooooooooeeewwc
""")
put(BASE,9,4,"""
--oooo
-oooooo
ooppkkro
opppppko
opppppbk
rppppbo
-rbbboo
.-kkro
""")
# Leave room in front of the nose for the expanding pouch.
for y in range(4,13):
    BASE[y]=BASE[y][3:]+ '...'
lines(BASE,13,"""
7 ooooooooooewecccc
7 oooocccccceeecccbb
6 ooocccccccceeecccbc
6 ooocccpppccccccckc
6 ooocccpppcccckcckc
6 oooccccccccccckkc
5 ooooocccccccccss
4 oooooocccccccss
4 ooooooccccccss
3 rooooocccccckppp
3 rooooccccccckpppb
3 rrooccccccccckbb
2 ckrrscccccccccs
2 skssccccccccccs
""")
PUFF = """
7 ooooooooooewecccc
7 oooocccccceeecccbbc
6 ooocccccccceeecccbccc
6 ooscccccccccccccckcccc
6 oscccppbppcccckcckccccc
6 osccppbppbpcccckkcccccc
5 oosccpppppcccccccccccccc
4 ooooscccccccccccccccccccs
4 oooooscccccccccccccccccs
3 rooooccrssccccccccccccss
3 rooooccckprrssccccccss
3 rroocccckpppbkrrssss
2 ckrrscccckkbbs
2 skssccccccccccs
"""
BIG = """
8 kkroooeeoowwco
8 oooooooeeewwccc
7 oooocccccceeeccccc
6 ooocccccceeeccccccbbc
5 ooccccccceeecccccccbccc
4 oscccccccccccccccccckcccc
3 oscccccppbpppccccckcckccccc
3 scccccppbppbppccccckkccccccc
3 scccccppbppbppcccccccccccccc
3 sccccccppppppccccccccccccccc
3 oscccccccccccccccccccccccccs
3 roscccccccccccccccccccccccs
3 roossscccccccccccccccccccss
2 ckroockrrssscccccccccccss
2 sksscckpppbkrrssssss
"""
# Deep contact stance and a raised, bent far foot on passing frames.
FEET = [
    """4 rssccccccccss
6 ppppsssssspppp
6 ppppb-----pppp""",
    """4 rsppccccccssbb
3 ppppp--------bbbbb
2 ppppb----------bbbbb""",
    """4 rssccccccssppp
7 sssbbbb---pp
10 bbbbb""",
    """4 rssbbccccccssp
4 bbbbb--------ppppp
4 bbbbb---------ppppb""",
    """4 rbbbcccccccss
3 bbbb----pppp
11 ppppb""",
]
SLEEP = blank()
lines(SLEEP,13,"""
14 oooo
9 ooooookkroo
7 ooooookppkroo----ooo
6 ooooookpppkoooooooppp
5 ooooookpppbooooowwokpp
4 oooooookbbooooooowwwop
4 oooooookoooooooooowwwo
3 roooooookoooooooooowwwo
3 roooooccrooooooeeooowwc
3 rooocccckoooooocceeecwcc
3 rooccccckoccccccccccccccb
3 rsccccccrkcccpppcccccccbb
3 rsccccccckcccpppcccckcckc
2 skrccccccckcccccccccckkcc
2 sksscccccccksscccccccccs
3 ssrsscccccppkkssccsskk
6 sssssspppbksppppbkppb
""")

def sprite(state,frame):
    low = frame in (2,4)
    if state=='asleep':
        low=frame in (3,4)
        g=SLEEP.copy()
        if low:
            g=['.'*32]+g[:20]+g[21:]
        g=rim(g)
        put(g,23 if low else 21,6 if low else 7,'kkkk --k -k kkkk')
        put(g,15 if low else 14, (3 if low else 5) - int(frame in (2,4)),'kkk --k -k kkk')
        return g
    g=BASE.copy()
    if state=='puffed':
        g[13:]=blank()[13:]
        lines(g,13,PUFF)
    if state=='bursting':
        g[11:]=blank()[11:]
        lines(g,11,BIG)
        g=['.'*32]+g[:-1]
    if low:
        g=['.'*32]+g[:-1]
    g[27:] = ['.'*32]*5
    lines(g,27,FEET[frame])
    g=rim(g)
    if state=='bursting':
        x,y=((0,2) if low else (0,0))
        put(g,x,y,'--d -dad -dad dwaad daaad -ddd')
    return g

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

def build():
    icons()
    sheet=Image.new('RGB',(1400,1024),'#FFF8EC')
    silhouettes=Image.new('RGB',(1024,256),'#FFF8EC')
    draw=ImageDraw.Draw(sheet)
    for j,state in enumerate(STATES):
        draw.text((12,128+j*256),state,fill='#502539',font=ImageFont.load_default(23),anchor='lm')
        frames=[]
        for i,pose in enumerate(POSES):
            im=render(sprite(state,i))
            big=im.resize((256,256),NN)
            name=f'{state}_{pose}.png'
            save(im,ROOT/'native'/name)
            save(big,ROOT/'x8'/name)
            sheet.paste(big,(120+i*256,j*256),big)
            if not i:
                silhouettes.paste('#502539',(256*j,0,256*j+256,256),big.getchannel('A'))
            if i:
                bg=Image.new('RGB',big.size,'#FFF8EC')
                bg.paste(big,mask=big)
                frames.append(bg)
        frames[0].save(ROOT/f'walk_preview_{state}.gif',save_all=True,
                       append_images=frames[1:],duration=[170,160,170,170],loop=0)
    silhouettes.save(ROOT/'silhouette_sheet.png')
    sheet.save(ROOT/'contact_sheet.png')

if __name__=='__main__':
    build()
