#!/usr/bin/env python3
"""Prepare the approved three-terminal HTML for deterministic video capture.

Read-only source; export into a new folder. The app ships the resulting MP4/JPEG,
not an embedded browser or Base64 copies of the demonstration's assets.
"""
import argparse
import json
from pathlib import Path
import re
import shutil
from PIL import Image

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--source', required=True, type=Path)
parser.add_argument('--cards', required=True, type=Path)
parser.add_argument('--localizations', required=True, type=Path,
                    help='Current AppOnboarding.xcstrings; English practice content is shared with the live tutorial')
parser.add_argument('--poster', required=True, type=Path)
parser.add_argument('--output', required=True, type=Path)
args = parser.parse_args()
if args.poster.read_bytes() != (args.source / 'assets' / 'device.jpg').read_bytes():
    raise SystemExit('Use the approved HTML Demo device poster; independent resizing changes the composition')
if args.output.exists():
    raise SystemExit('Use a new output folder; do not overwrite a prior render')
args.output.mkdir(parents=True)
assets = args.output / 'assets'
assets.mkdir()
source = args.source / 'template.html'
html = source.read_text()
css = re.search(r'<style>(.*?)</style>', html, re.S).group(1)
motion = json.loads((args.source / 'ae-motion-samples.json').read_text())
screen = json.loads((args.source / 'screen-motion-samples.json').read_text())
cards = json.loads(args.cards.read_text())
if len(cards) != 6 or len(motion['frames']) != 211:
    raise SystemExit('Expected six tutorial cards and 211 approved motion samples')
strings = json.loads(args.localizations.read_text())['strings']
def copy(name):
    return strings['onboarding.tutorial.' + name]['localizations']['en']['stringUnit']['value']
by_id = {card['id']: card for card in cards}
voice, waiting = by_id['onboarding-A'], by_id['onboarding-B']
if voice['state'] != 'READY' or waiting['state'] != 'WORKING':
    raise SystemExit('Export the initial practice board, before voice submission or clarification')
voice.update(title=copy('practiceTitle'), prompt=copy('practiceContextPrompt'),
             reply=copy('practiceContext'), items=[copy('practiceContext')])
waiting.update(title=copy('waitingTitle'), prompt=copy('waitingPrompt'),
               reply=copy('waitingPrompt'), items=[copy('waitingPrompt')])
# End after the last row has entered, rather than holding the completed screen
# for the remainder of the original seven-second demo. Keep all source motion.
settled_screen_time = max((len(cards) - 1) * screen['rowStagger']
                          + (len(screen['row']) - 1) / screen['fps'], 1.4)
last_frame = next(i for i, frame in enumerate(motion['frames'])
                  if not any(window['active'] for window in frame['windows'])
                  and frame['sourceTime'] - screen['videoStartInSource'] >= settled_screen_time)
duration = (last_frame + 1) / 30
for name in ['Geist-Regular.ttf', 'GeistMono-Regular.ttf', 'SpaceGrotesk.ttf', 'codex.png'] + [
        f'terminal-header-{i}.png' for i in range(1, 4)]:
    shutil.copyfile(args.source / 'assets' / name, assets / name)
shutil.copyfile(args.poster, assets / 'device.jpg')
for token, name in [('GEIST','Geist-Regular.ttf'),('MONO','GeistMono-Regular.ttf'),('SPACE','SpaceGrotesk.ttf')]:
    css = css.replace('__' + token + '__', 'assets/' + name)
# Preserve the original 2560x1600 composition, device and screen projection.
# The source surface strips contain old terminal text. Use the source CSS's
# #252323 body fill; stretching those strips doubles up stale/new copy.
# No independent scaling or translation of the terminal group.
# Sample only silhouette geometry. The supplied raster itself remains unchanged.
# A rectangular foreground cut also includes its black matte and hides windows
# outside the device. Follow both visible edges row by row instead.
image = Image.open(args.poster).convert('RGB').resize((2560, 1600))
pixels = image.load()
spans = []
for y in range(740, 1340):
    lit = [x for x in range(1000, 1620) if max(pixels[x, y]) > 8]
    if lit:
        spans.append((y, min(lit), max(lit) + 1))
if not spans or spans[0][0] > 790 or spans[-1][0] < 1300:
    raise SystemExit('Cannot locate the complete product silhouette')
left = [(a-.5, y) for y, a, b in spans]
right = [(b+.5, y) for y, a, b in reversed(spans)]
outline = ','.join(f'{x/2560*100:.5f}% {y/1600*100:.5f}%' for x,y in left+right)
css += '.foreground{clip-path:polygon('+outline+')}'
css += '''
body{margin:0;background:#000;overflow:hidden}.stage{width:2560px;height:1600px;transform:scale(.5)}
'''
js = '''
const MOTION=__MOTION__,SCREEN_MOTION=__SCREEN__,data=__DATA__;
const colors={WAITING:'#fee62a',READY:'#72ff47',WORKING:'#4eafff',IDLE:'#aaaaaa',ERROR:'#ff5473',UNKNOWN:'#929292'};
const terminalMap=[{dataIndex:5,bounds:[1455,2065,3090,1882]},{dataIndex:0,bounds:[1558,2008,2884,1984]},{dataIndex:3,bounds:[1622,2016,2919,1969]}];
const esc=s=>String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
document.querySelector('#windows').innerHTML=terminalMap.map((m,i)=>{const d=data[m.dataIndex];return `<div class="plane"><article class="terminal" style="left:${m.bounds[0]}px;top:${m.bounds[1]}px;width:${m.bounds[2]}px;height:${m.bounds[3]}px"><img class="ae-header" src="assets/terminal-header-${i+1}.png"><div class="content"><p class="prompt">${esc(d.prompt)}</p><p class="response">${esc(d.reply)}</p><div class="work">${d.items.map((text,j)=>`<div class="work-line">${d.state==='READY'?'✓':j+1+'.'} ${esc(text)}</div>`).join('')}</div>${d.options?`<div class="options">${d.options.map((text,j)=>`<span>${j===0?'›':' '} ${esc(text)}</span>`).join('')}</div>`:''}<div class="terminal-status">○ ${esc(d.state)} · ${esc(d.title)}</div></div></article></div>`}).join('');
document.querySelector('.rows').innerHTML=data.map((d,i)=>`<div class="row ${i===0?'selected':''}" style="--state:${colors[d.state]}"><span class="status"><i class="dot"></i>${esc(d.state)}</span><span class="name">${esc(d.title)}</span></div>`).join('');
const clamp=x=>Math.max(0,Math.min(1,x));
const sample=(values,seconds)=>values[Math.max(0,Math.min(values.length-1,Math.floor(seconds*60)))];
function render(time){
 const t=Math.max(0,Math.min(__END_TIME__,time)),f=MOTION.frames[Math.min(__LAST_FRAME__,Math.floor(t*30+1e-7))];
 document.querySelectorAll('.plane').forEach((el,i)=>{const w=f.windows[i],x=w.position[0]+MOTION.adaptationOffset[0],y=w.position[1]+MOTION.adaptationOffset[1];el.style.transform=`translate(${x}px,${y}px) rotate(${w.rotation}deg) scale(${w.scale[0]/100},${w.scale[1]/100}) translate(${-w.anchor[0]}px,${-w.anchor[1]}px)`;el.style.opacity=w.active?clamp(w.opacity/[45,55,50][i])*[.40,.50,.60][i]:0;el.style.zIndex=i+1;});
 const screenTime=f.sourceTime-SCREEN_MOTION.videoStartInSource;
 document.querySelector('.screen').style.opacity=screenTime>=0?1:0;
 document.querySelector('.bar-content').style.transform=`translateX(${sample(SCREEN_MOTION.headerX,screenTime)}px)`;
 document.querySelectorAll('.row').forEach((el,i)=>{const age=screenTime-i*SCREEN_MOTION.rowStagger,r=sample(SCREEN_MOTION.row,age);el.style.opacity=age<0?0:r.opacity;el.style.transform=`translateY(${r.y}px) scale(${r.scale})`;const focus=sample(SCREEN_MOTION.focus,Math.min(screenTime,1.4));el.style.setProperty('--focus-alpha',screenTime<0?0:(i===0?focus[0]:0));});
 document.querySelector('.scrolltrack').style.opacity=clamp((screenTime-1)/.2);
}
window.demo={seek:render,data:()=>data};render(0);
'''
for token, value in [('MOTION',motion),('SCREEN',screen),('DATA',cards)]:
    js=js.replace('__'+token+'__',json.dumps(value,ensure_ascii=False).replace('</','<\\/'))
js = js.replace('__END_TIME__', str(last_frame / 30)).replace('__LAST_FRAME__', str(last_frame))
stage = '''<div class="stage"><img class="hardware" src="assets/device.jpg"><div id="windows"></div><img class="foreground" src="assets/device.jpg"><div class="screen"><div class="board"><div class="board-bar"><div class="bar-content"><span class="quota-group"><img src="assets/codex.png"><span>5H</span><em>72%</em></span><span class="quota-group"><img src="assets/codex.png"><span>USAGE</span><em>128K</em></span></div></div><div class="list-viewport"><div class="rows"></div></div><div class="scrolltrack"><div class="scrollthumb"></div></div></div></div></div>'''
page='<!doctype html><meta charset="utf-8"><title>Onboarding Agent transfer</title><style>'+css+'</style>'+stage+'<script>'+js+'</script>'
if re.search(r'__[A-Z_]+__',page) or 'base64,' in page:
    raise SystemExit('Unresolved asset or inline binary payload')
(args.output/'index.html').write_text(page)
(args.output/'provenance.json').write_text(json.dumps({'source':str(source),'cards':cards,'localizations':str(args.localizations),'duration':duration,'frameCount':last_frame+1,'fps':30,'size':[2560,1600],'poster':str(args.poster),'windowFraming':'original','firstRowSelection':'fixed','foregroundSilhouetteRows':len(spans),'deviceBounds':[min(a for y,a,b in spans)/2,spans[0][0]/2,(max(b for y,a,b in spans)-min(a for y,a,b in spans))/2,(spans[-1][0]+1-spans[0][0])/2]},ensure_ascii=False,indent=2))
print(args.output/'index.html')
