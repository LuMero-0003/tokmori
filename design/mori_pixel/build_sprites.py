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
10 ooooooooooewecccc
9 ooooocccccceeecccbb
8 oooccccccccceeecccbc
7 oooccckkcpppccccccckc
6 ooocccccccpppcckccckc
6 oooccckkcccccccckkkc
5 ooooooccccccccccccs
4 ooooooocccccccccss
4 ooooooccccccccss
3 rooooocccccccccpp
3 roooocccccckccpppb
3 rroocccccccckkbb
2 ckrrsccccccccck
2 skssccccccccccs
4 rssccccccccss
7 sssssssss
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
PUFF = """
10 oooscccccceeecwcc
9 ooscccccccceeecccbb
8 ooscccccccccccccccbcc
7 oosccppbppcccccccckccp
6 oosccppbppbccccckcckccp
6 oosccccpppccccccckkkccc
5 oooscccccccccccckcckcccs
4 ooooscccccccccccsccccccs
4 oooooscccccccccrcccccss
3 roooooossccccrrscccss
3 rooooccccrrrrssss
"""
BIG = """
11 bbbooooeeoowwco
11 kkroooooeeewwcc
10 oooccccccooeeccccc
9 oocccccccceeeccccbb
8 oocccccccceeccccccbcp
7 oocccppbppbccccccckccpp
6 oscccppbppbppccckcckcccp
6 sccccppbppbcccccckkkcccc
5 osccccccccccccccckcckcccs
4 oosccccccccccccccccccccccs
4 oooscccccccccccccsccccccs
3 rooooscccccccccccrcccccss
3 rooooossccccccccrscccss
3 rrooccccrrssssrrssss
"""
# Lower rows include the belly so the toes stay attached throughout the step.
FEET = [
    """4 rssccccccccss
6 ppppsssssspppp
6 ppppb------ppppb""",
    """4 rssccccccccss
4 ppppssssssssssbbbbbb
4 bpppb---------sbbbb""",
    """4 rssccccccccsspp
6 ssssbbbbss
10 bbbbb""",
    """4 rssccccccccss
5 bbbbsssssssssspppp
5 bbbbb--------spppp""",
    """4 rssccccccccss
6 bbsssspppp
12 ppppb""",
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
        lines(g,13,PUFF)
        put(g,20,11,'eeewwc eweccc')
        put(g,21,14,'--cbbbc --ccbcc cccckcc ckcckcc cckkkcc ckcckcc')
    if state=='bursting':
        lines(g,10,BIG)
        put(g,21,13,'--cbbbcc --ccbccp cccckccpp ckcckccpp cckkkcccc ckcckcccc')

    if state!='calm':
        put(g,13,23,'cckpppks ckppppb cckbb cccs')
    if low:
        g=['.'*32]+g[:-1]
    g[27:] = ['.'*32]*5
    lines(g,27,FEET[frame])
    if frame in (1,3):
        n=STATES.index(state)
        for y in (28,29):
            row=g[y]
            g[y]=row[:14]+row[14+n:]+'.'*n
        if n==0:
            put(g,21,27,'bb' if frame==1 else 'p')
    g=rim(g)
    if state=='bursting':
        put(g,27,2+int(low),'-dd dwad daad dad d')
    return g

def save(im,path):
    path.parent.mkdir(exist_ok=True)
    im.save(path)

def tray(state):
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
    put(g,5,10,'kckkck ckkkkc')
    if state in ('puffed','bursting'):
        put(g,1,8,'-c----------c cpbp------pbpc cppc------cppc sccc------cccs -scc------ccs --ssssssssss')
    if state=='bursting':
        put(g,3,6,'ee------ee ooee--eeoo eecc--ccee')
        put(g,12,2,'.. .. ..')
    elif state=='asleep':
        put(g,3,7,'eoooowoooe ceecwwceec')
        put(g,11,2,'... ... ...')
    g=rim(g)
    if state=='bursting':
        put(g,13,1,'-d dad da d')
    if state=='asleep':
        put(g,12,0,'kkk --k -k kkk')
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
            if i:
                bg=Image.new('RGB',big.size,'#FFF8EC')
                bg.paste(big,mask=big)
                frames.append(bg)
        frames[0].save(ROOT/f'walk_preview_{state}.gif',save_all=True,
                       append_images=frames[1:],duration=[170,160,170,170],loop=0)
    sheet.save(ROOT/'contact_sheet.png')

if __name__=='__main__':
    build()
