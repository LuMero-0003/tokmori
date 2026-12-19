// node make_pat.js   (no dependencies or input audio)
const fs = require('node:fs');
const rate = 48000, ms = rate / 1000, tau = Math.PI * 2;
const out = new Float64Array(1150 * ms);
let seed = 73621;
function noise() {
  seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
  return seed / 2147483648 - 1;
}
// Narrow bands of air for the contact and release.
function air(freq, width) {
  const r = Math.exp(-Math.PI * width / rate);
  const a = 2*r*Math.cos(tau*freq/rate);
  let u = 0, v = 0;
  return () => {
    const y = a*u - r*r*v + Math.sqrt(6*(1-r*r))*Math.sin(tau*freq/rate)*noise();
    v = u; u = y;
    return y;
  };
}
function ramp(x) {
  x = Math.max(0, Math.min(1,x));
  return x*x*(3-2*x);
}
const bell = x => Math.exp(-x*x/2);
function pat(index, pitch, level) {
  const high = pitch > 160, first = index === 0;
  const puff = air(690,380), hiss = air(2750,850), edge = air(5300,2100);
  let phase = 0;
  for(let i=0; i<150*ms; i++) {
    const t = i/ms, s = t - (first ? 20 : high ? 10 : 16);
    const f = pitch + (high ? 7*bell((s-14)/12)-24*ramp((s-37)/24)
                            : 27*Math.exp(-Math.max(s,0)/12)-8*ramp((s-24)/38));
    phase += tau*f/rate;
    const open = ramp((s+5)/13);
    const close = ramp((s-26)/25);
    const body = open*(1-.045*ramp((s-15)/25))*
      (1-ramp((s-(high?37:first?30:40))/(high?24:32)));
    let voice = Math.sin(phase);
    for(let k=2;k<=19;k++) {
      const hz = f*k;
      const low = (high ? .68 : .82)/k/(1+(hz/1050)**4);
      const mid = .205*bell((hz-685)/115);
      const top = .24*bell((hz-1190-275*ramp((s-9)/23))/98);
      const sheen = .032*bell((hz-2600)/220);
      const lag = Math.atan((hz-640)/100)+Math.atan((hz-1300)/130);
      voice += (low+mid+top+sheen)*(1-.91*close)*Math.sin(k*phase-lag-3.25);
    }
    const p = puff(), h = hiss(), e = edge();
    const contact = bell((t-2.8)/1.6)*(.045*p+.038*h+.009*e)
      + .074*Math.sin(tau*145*t/1000)*Math.exp(-t/11);
    const breath = (.022*p+.007*h+.003*e)*bell((t-12)/7);
    const release = (.010*h+.0015*e)*bell((t-(high?75:88))/17)
      + (high ? .003 : .008)*h*bell((t-113)/4);
    const y = .46*body*voice*(1+.065*Math.sin(.32*t+index)) + contact + breath + release
      + body*(.004*e+.004*h);
    out[index*200*ms+i] = level*Math.tanh(1.32*y)*ramp(t/.8)*ramp((150-t)/10);
  }
}
[126,120,186,187,119,120].forEach((f,i)=>pat(i,f,[1,.99,1,1.01,.96,.98][i]));
// A few quiet early reflections, confined to each pat.
for(let start=0;start<out.length;start+=200*ms) {
  for(let i=150*ms-1;i>=0;i--) {
    for(const [delay,amount] of [[211,.052],[375,.045],[586,.033],[859,.025],[1399,-.018]]) {
      if(i>=delay) out[start+i]+=amount*out[start+i-delay]*ramp((150-i/ms)/12);
    }
  }
}
const wav = Buffer.alloc(44+2*out.length);
wav.write('RIFF'); wav.writeUInt32LE(wav.length-8,4); wav.write('WAVEfmt ',8);
wav.writeUInt32LE(16,16); wav.writeUInt16LE(1,20); wav.writeUInt16LE(1,22);
wav.writeUInt32LE(rate,24); wav.writeUInt32LE(rate*2,28);
wav.writeUInt16LE(2,32); wav.writeUInt16LE(16,34);
wav.write('data',36); wav.writeUInt32LE(out.length*2,40);
const gain = 32767*10**(-1.15/20)/out.reduce((m,x)=>Math.max(m,Math.abs(x)),0);
out.forEach((v,i)=>wav.writeInt16LE(Math.round(v*gain),44+i*2));
fs.writeFileSync('pat_new.wav',wav);
