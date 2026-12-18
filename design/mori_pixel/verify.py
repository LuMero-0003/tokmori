"""Offline checks against decoded exports. Run without -O."""
from PIL import Image
from build_sprites import ROOT, PAL, STATES, POSES, NN, sprite, render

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
    assert len(parts)=={'asleep':3,'bursting':2}.get(state,1),state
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

assert len(list((ROOT/'native').glob('*.png')))==20
assert len(list((ROOT/'x8').glob('*.png')))==20
sil=Image.open(ROOT/'silhouette_sheet.png')
assert sil.size==(1024,256)
sheet=Image.open(ROOT/'contact_sheet.png')
assert sheet.size==(1400,1024)
for j,state in enumerate(STATES):
    heights=[]
    frames=[]
    for i,pose in enumerate(POSES):
        name=f'{state}_{pose}.png'
        native=read('native/'+name,32)
        assert native.getbbox()[3]==31,name
        grid=sprite(state,i)
        heights.append(check_grid(grid,state))
        exact(native,render(grid),name)
        big=read('x8/'+name,256)
        exact(big,native.resize((256,256),NN),name)
        bg=Image.new('RGB',big.size,'#FFF8EC')
        bg.paste(big,mask=big)
        x,y=120+256*i,256*j
        exact(bg,sheet.crop((x,y,x+256,y+256)),name)
        if not i:
            mask=Image.new('RGB',big.size,'#FFF8EC')
            mask.paste('#502539',(0,0,256,256),big.getchannel('A'))
            exact(mask,sil.crop((256*j,0,256*j+256,256)),state)
            if j<3:
                assert native.crop((0,14,32,22)).getbbox()[2]==(26,30,32)[j]
        else:
            frames.append(bg)
            if j<3:
                feet=[x for x,t in enumerate(grid[29]) if t in 'pb']
                if i in (1,3):
                    assert feet[-1]-feet[0]>=12
                    assert grid[29][feet[0]]==('p' if i==1 else 'b')
                else:
                    assert feet[-1]-feet[0]<=5
            if state=='bursting':
                drop=[(x,y) for y,row in enumerate(grid) for x,t in enumerate(row) if t=='d']
                assert min(y for x,y in drop)==(0 if i%2 else 2)
                assert sum(row[:5].count('w') for row in grid[:8])==1
    assert [h-heights[0] for h in heights[1:]]==([0,0,1,1] if state=='asleep' else [0,1,0,1])
    assert len({im.tobytes() for im in frames})==4
    with Image.open(ROOT/f'walk_preview_{state}.gif') as gif:
        assert gif.n_frames==4 and gif.info['loop']==0
        for idx,im in enumerate(frames):
            gif.seek(idx)
            assert gif.info['duration']==[170,160,170,170][idx]
            exact(gif,im,(state,idx))
    stem='tray/tray_'+state
    t=read(stem+'.png',16)
    if j<3:
        assert t.crop((0,10,16,11)).getbbox()==(2-j,0,14+j,1)
    exact(read(stem+'_x16.png',256),t.resize((256,256),NN),stem)
    icon(t,stem+'.ico',(16,24,32,48))
app=read('app_icon_32.png',32)
exact(read('app_icon_1024.png',1024),app.resize((1024,1024),NN),'app')
icon(app,'app_icon.ico',(16,32,48,256))
assert len(seen)<=12
print(f'PASS: 20 native + 20 exact x8, {len(seen)} opaque colors, binary alpha, y=30, outlines, clusters, bob, stride, drop, both sheets, 4 GIFs, 5 icon sets.')

