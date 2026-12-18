"""Offline checks against decoded exports. Run without -O."""
from PIL import Image
from build_sprites import *

if not __debug__:
    raise RuntimeError('Assertions must be enabled')
colors={tuple(bytes.fromhex(h))+(255,) for h in PAL.values()}
seen=set()
assert len(colors)==len(PAL)<=12

def read(path,n):
    with Image.open(ROOT/path) as src:
        assert src.format=='PNG' and src.size==(n,n), path
        im=src.convert('RGBA')
    pixels=set(im.get_flattened_data() if hasattr(im,'get_flattened_data') else im.getdata())
    assert {p[3] for p in pixels}=={0,255}, path
    opaque={p for p in pixels if p[3]}
    assert opaque and opaque<=colors, path
    seen.update(opaque)
    return im

def exact(im,other,label):
    assert im.size==other.size and im.convert('RGBA').tobytes()==other.convert('RGBA').tobytes(),label

def check_grid(g,state):
    assert len(g)==32 and all(len(row)==32 for row in g)
    points={(x,y) for y,row in enumerate(g) for x,t in enumerate(row) if t!='.'}
    assert max(y for x,y in points)==30
    parts=[]
    while points:
        part={points.pop()}
        todo=list(part)
        while todo:
            x,y=todo.pop()
            for i in range(x-1,x+2):
                for j in range(y-1,y+2):
                    if (i,j) in points:
                        points.remove((i,j))
                        part.add((i,j))
                        todo.append((i,j))
        assert len(part)>1,part
        parts.append(part)
    assert len(parts)=={'asleep':4,'bursting':2}.get(state,1),state
    body=max(parts,key=len)
    for x,y in body:
        if any((i,j) not in body for i,j in ((x-1,y),(x+1,y),(x,y-1),(x,y+1))):
            assert g[y][x]=='k',(state,x,y)
        assert g[y][x:x+2]+g[y+1][x:x+2]!='kkkk',(state,x,y)
    # Flood the exterior to expose pinholes and enclosed gaps.
    holes={(x,y) for x in range(32) for y in range(32)}-body
    todo=[(0,0)]
    while todo:
        x,y=todo.pop()
        if (x,y) in holes:
            holes.remove((x,y))
            todo.extend(((x-1,y),(x+1,y),(x,y-1),(x,y+1)))
    assert not holes,(state,holes)
    return min(y for x,y in body)

def icon(im,path,sizes):
    with Image.open(ROOT/path) as f:
        assert f.ico.sizes()=={(n,n) for n in sizes}
        for n in sizes:
            exact(f.ico.getimage((n,n)),im.resize((n,n),NN),(path,n))



from math import dist
from statistics import mean

def check_movie(path,frames,loop):
    # GIF encoders coalesce adjacent identical images, including sleep's settle.
    expected=[]
    for im,ms in frames:
        if expected and expected[-1][0].tobytes()==im.tobytes():
            expected[-1][1]+=ms
        else:
            expected.append([im,ms])
    with Image.open(path) as gif:
        assert gif.n_frames==len(expected),path
        assert gif.info.get('loop')==(0 if loop else None),path
        for i,(im,ms) in enumerate(expected):
            gif.seek(i)
            assert gif.info['duration']==ms,(path,i)
            exact(gif,im,(path,i))

def origin(mask):
    return min(x for x,y in mask),min(y for x,y in mask)

def shape(mask):
    x,y=origin(mask)
    return frozenset((i-x,j-y) for i,j in mask)

def centre(mask):
    return tuple(map(mean,zip(*mask)))

def changes(g,h):
    return sum(a!=b for a,b in zip(''.join(g),''.join(h)))

def upper(g):
    cells={(x,y):c for y,row in enumerate(g[:26]) for x,c in enumerate(row)
           if c not in '.ad' and not (x<5 and y<9)}
    x,y=origin(cells)
    return offset(cells,-x,-y)

def boundary(a,b):
    for part in a:
        if part=='glint':
            continue
        assert max(abs(x-y) for x,y in zip(origin(a[part]),origin(b[part])))<=1,(part,origin(a[part]),origin(b[part]))
    assert dist(centre(a['eye']),centre(b['eye']))<=1

def motion(stage,c,gs,masks):
    label=stage,c
    pairs=list(zip(masks,masks[1:]))
    if c in LOOPS:
        pairs.append((masks[-1],masks[0]))
        assert changes(gs[-1],gs[0])<=max(map(changes,gs,gs[1:])),label
        assert all(changes(g,h)>0 for g,h in zip(gs,gs[1:])),label
    area=[1024-''.join(g).count('.') for g in gs]
    deviation=max(abs(n/mean(area)-1) for n in area)
    assert deviation<=.06,(label,area)
    for a,b in pairs:
        assert dist(centre(a['eye']),centre(b['eye']))<=(2 if c in ('lookup_in','lookup_out') else 1),label
    for g,m in zip(gs,masks):
        assert all(g[y][x] in 'ew' for x,y in m['eye']),label
        assert all((x,y) in m['eye'] for x,y in m['glint']),label
    if c in ('idle','sleep'):
        assert len({shape(m['body']) for m in masks})>=3,label
        for foot in ('hind_near','hind_far'):
            assert all(a[foot]==b[foot] for a,b in pairs),label
            assert all(len({g[y][x] for g in gs})==1 for x,y in masks[0][foot]),label
    if c=='walk':
        for part in ('head','ear_near','ear_far','cheek','forepaw'):
            assert sum(a[part]!=b[part] for a,b in pairs)>=2,(label,part)
        def heights(part):
            ys=[origin(m[part])[1] for m in masks]
            assert 1<=max(ys)-min(ys)<=2,(part,ys)
            return ys
        head,body=heights('head'),heights('body')
        assert all(body[i]!=min(body) or head[i]!=min(head) for i in range(6)),label
        assert all(body[i]==min(body) and head[(i+1)%6]==min(head) for i in (2,5))
        widths=[max(x for x,y in m['body'])-origin(m['body'])[0]+1 for m in masks]
        assert widths==[widths[0]+d for d in (0,1,-1,0,1,-1)],widths
        good=0
        for i,(a,b) in enumerate(pairs):
            moves=[]
            for p in ('head','body','feet'):
                first,last=[m[p] if p!='feet' else m['hind_near']|m['hind_far'] for m in (a,b)]
                if first==last:
                    break
                moves.append(p if shape(first)!=shape(last) else
                             tuple(y-x for x,y in zip(origin(first),origin(last))))
            if len(set(moves))==3 and upper(gs[i])!=upper(gs[(i+1)%6]):
                good+=1
        assert good>=4,(label,good)
        for foot in ('hind_near','hind_far'):
            steps=[]
            for a,b in pairs:
                if all(max(y for x,y in m[foot])==29 for m in (a,b)):
                    steps.append(max(x for x,y in b[foot])-max(x for x,y in a[foot]))
            assert steps==[-2,-2,-2],(label,foot,steps)
        for i,g in enumerate(gs):
            feet=[x for x,t in enumerate(g[29]) if t in 'pb']
            if i in (0,3):
                assert feet[-1]-feet[0]>=12 and g[29][feet[0]]==('p' if i==0 else 'b')
            if i in (2,5):
                assert feet[-1]-feet[0]<=5
            if stage=='bursting':
                assert min(y for y,row in enumerate(g) if 'd' in row)==i//2
                assert sum(row[:5].count('w') for row in g[:8])==1
        print(f'{stage} walk: {good}/6 non-rigid, head {head}, torso {body}, step -2')
    return deviation

raw=(ROOT/'native/manifest.json').read_bytes()
assert raw==(ROOT/'x8/manifest.json').read_bytes()
data=json.loads(raw)
assert data['frameSize']==32 and data['scale']==8 and set(data['clips'])==set(STATES)
sil=Image.open(ROOT/'silhouette_sheet.png')
sheet=Image.open(ROOT/'contact_sheet.png')
assert sil.size==(1024,256) and sheet.size==(2208,6532)
names=set()
aliases={}
row=0
worst=0
for j,state in enumerate(STATES):
    catalog=data['clips'][state]
    counts=({'sleep':8,'sleep_twitch':4} if j==3 else
            dict(walk=6,idle=6,blink=3,fidget=8,lookup_in=3,lookup_hold=2,lookup_out=2))
    assert set(catalog)==set(counts)
    parts={}
    movies={}
    for clip,frames in clips(state).items():
        entry=catalog[clip]
        assert entry['loop']==(clip in LOOPS)
        assert len(entry['frames'])==len(frames)==counts[clip]
        gs=[]
        masks=parts[clip]=[]
        movie=movies[clip]=[]
        for i,(meta,f) in enumerate(zip(entry['frames'],frames)):
            name=filename(state,clip,i)
            assert meta==dict(file=name,ms=f['ms']) and name not in names
            names.add(name)
            native=read('native/'+name,32)
            assert native.getbbox()[3]==31,name
            grid,layers=compose(state,f)
            check_grid(grid,state)
            gs.append(grid)
            masks.append(layers)
            exact(native,render(grid),name)
            big=read('x8/'+name,256)
            exact(big,native.resize((256,256),NN),name)
            bg=backed(big)
            movie.append((bg,meta['ms']))
            x,y=160+256*i,284*row
            exact(bg,sheet.crop((x,y,x+256,y+256)),name)
            if clip in ('idle','sleep') and not i:
                aliases[state+'_idle.png']=name
                mask=Image.new('RGB',big.size,BG)
                mask.paste('#502539',(0,0,256,256),big.getchannel('A'))
                exact(mask,sil.crop((256*j,0,256*j+256,256)),state)
                if j<3:
                    assert native.crop((0,14,32,22)).getbbox()[2]==(26,30,32)[j],name
        worst=max(worst,motion(state,clip,gs,masks))
        check_movie(ROOT/'preview'/f'{state}_{clip}.gif',movie,entry['loop'])
        row+=1
    base=parts['sleep' if j==3 else 'idle'][0]
    for c,seq in parts.items():
        if c not in LOOPS:
            starts=parts['lookup_hold'] if c=='lookup_out' else [base]
            ends=parts['lookup_hold'] if c=='lookup_in' else [base]
            for m in starts:
                boundary(m,seq[0])
            for m in ends:
                boundary(seq[-1],m)
    check_movie(ROOT/'preview'/f'{state}_showreel.gif',[f for c in reel(state) for f in movies[c]],True)
    cycle='sleep' if j==3 else 'walk'
    legacy=[]
    for i,n in enumerate((0,2,3,5)):
        name=f'{state}_walk_{i}.png'
        target=catalog[cycle]['frames'][n]['file']
        if j==3:
            aliases[name]=target
        else:
            assert name==target
        legacy.append(movies[cycle][n])
    assert len({im.tobytes() for im,ms in legacy})==4
    check_movie(ROOT/f'walk_preview_{state}.gif',legacy,True)
    stem='tray/tray_'+state
    t=read(stem+'.png',16)
    if j<3:
        assert t.crop((0,10,16,11)).getbbox()==(2-j,0,14+j,1)
        assert Image.open(ROOT/'preview'/f'onion_{state}_walk.png').size==(256,256)
    exact(read(stem+'_x16.png',256),t.resize((256,256),NN),stem)
    icon(t,stem+'.ico',(16,24,32,48))
assert data['aliases']==aliases and not names.intersection(aliases)
for folder in ('native','x8'):
    path=ROOT/folder
    assert {p.name for p in path.glob('*.png')}==names|set(aliases)
    for alias,target in aliases.items():
        assert (path/alias).read_bytes()==(path/target).read_bytes()
app=read('app_icon_32.png',32)
exact(read('app_icon_1024.png',1024),app.resize((1024,1024),NN),'app')
icon(app,'app_icon.ico',(16,32,48,256))
assert len(seen)==len(colors)==11
print(f'PASS: {row} clips, {len(names)} frames + {len(aliases)} aliases per scale, exact x8, 11 colors, binary alpha, y=30, outlines, clusters, volume {worst:.2%} max, eyes, feet, seams, loops, manifests, sheets, 31 GIFs, 5 icon sets.')
