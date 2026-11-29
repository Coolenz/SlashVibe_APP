#!/usr/bin/env python3
"""Import supplied JPEG animation sequences into the shared onboarding canvas.
Requires Pillow, NumPy and ffmpeg. Originals are read-only; export to a staging folder.
"""
import argparse
import hashlib
import json
import math
import subprocess
from pathlib import Path

import numpy as np
from PIL import Image

FPS = 25
SIZE = (2560, 1600)
MAPPING = {1: 'right', 2: 'left', 3: 'down', 4: 'up', 5: 'button1', 6: 'button2', 7: 'button3'}
KEYS = {'button3': (480, 318, 72, 120), 'button2': (552, 318, 72, 120), 'button1': (624, 318, 72, 120)}


def sequence(folder):
    paths = sorted(folder.glob('*.jpg'), key=lambda p: int(p.stem.split('.')[-1]))
    if not paths:
        raise ValueError(f'No JPEG frames: {folder}')
    return paths


def image(path, small=False):
    im = Image.open(path)
    if small:
        im.draft('RGB', (1280, 800))
        im = im.resize((1280, 800))
    return im.convert('RGB')


def bounds(im):
    a = np.asarray(im)
    y, x = np.where(a.max(axis=2) > 15)
    if not len(x):
        raise ValueError('Empty product frame')
    return np.array([x.min(), y.min(), x.max() + 1, y.max() + 1], dtype=float)


def hull(points):
    points = sorted(set(map(tuple, points)))
    def cross(a, b, c):
        return (b[0]-a[0])*(c[1]-a[1]) - (b[1]-a[1])*(c[0]-a[0])
    lower, upper = [], []
    for p in points:
        while len(lower) >= 2 and cross(lower[-2], lower[-1], p) <= 0:
            lower.pop()
        lower.append(p)
    for p in reversed(points):
        while len(upper) >= 2 and cross(upper[-2], upper[-1], p) <= 0:
            upper.pop()
        upper.append(p)
    return lower[:-1] + upper[:-1]


def switch_mask(im, scale, translation):
    a = np.asarray(im.resize((1280, 800))).astype(int)
    y, x = np.where((a[:,:,1] > a[:,:,0]+20) & (a[:,:,1] > a[:,:,2]+30) & (a[:,:,1] > 80))
    if not len(x):
        return []  # The closed lid physically occludes the switch.
    # At this resolution there is only one colored surface: the micro switch.
    if len(x) > 2000:
        raise ValueError('Unexpected green surfaces in supplied render')
    outline = hull(zip(x, y))
    if len(outline) < 3:
        return []  # Subpixel sliver while the lid still occludes the switch.
    return project(outline, scale, translation)


def project(points, scale, translation):
    return [[round(x*scale+translation[0], 4), round(y*scale+translation[1], 4)] for x, y in points]


def transform(im, scale, translation, source_size):
    # Full-resolution input, one resampling pass. Logical source coordinates are
    # 1280x800 even for the 2398px-high controller JPEGs.
    sx, sy = source_size[0]/1280, source_size[1]/800
    return im.transform(SIZE, Image.Transform.AFFINE,
        (sx/(2*scale), 0, -translation[0]*sx/scale,
         0, sy/(2*scale), -translation[1]*sy/scale),
        Image.Resampling.BICUBIC, fillcolor=(0, 0, 0))


def ellipse(cx, cy, rx, ry):
    return [[cx+rx*math.cos(i*math.tau/96), cy+ry*math.sin(i*math.tau/96)] for i in range(96)]


def key_surface(im, name):
    """Measure the key including its lower lip, stopping at the dark seam."""
    a = np.asarray(im.resize((1280, 800))).mean(axis=2)
    x, y, w, h = KEYS[name]
    level = np.median(a[y+35:y+80, x+12:x+w-12])
    threshold = level * 0.84
    rows = np.median(a[y-3:y+h+3, x+12:x+w-12], axis=1) > threshold
    cols = np.median(a[y+35:y+80, x:x+w], axis=0) > threshold
    def central_run(values, center):
        if not values[center]:
            raise ValueError(f'Cannot locate key top face: {name}')
        left = right = center
        while left > 0 and values[left-1]: left -= 1
        while right+1 < len(values) and values[right+1]: right += 1
        return left, right
    top, bottom = central_run(rows, 60)
    # The lower lip is darker than the main face but still belongs to the key.
    # Stop at the seam before the base, rather than trimming it to the lit face.
    full_rows = np.median(a[y-3:y+h+12, x+12:x+w-12], axis=1) > level * 0.50
    _, bottom = central_run(full_rows, 60)
    left, right = central_run(cols, w//2)
    left, right = x+left-0.5, x+right+0.5
    top, bottom = y-3+top-0.5, y-3+bottom+0.5
    if right-left < 60 or bottom-top < 100:
        raise ValueError(f'Unexpected key face bounds: {name}')
    return [[left,top], [right,top], [right,bottom], [left,bottom]]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--controls', type=Path, required=True)
    parser.add_argument('--front', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--analysis', type=Path, required=True, help='Measured per-frame cap translations JSON')
    args = parser.parse_args()
    dest = args.output
    if dest.exists() and any(dest.iterdir()):
        raise ValueError('Use a new empty output folder; never overwrite an earlier export')
    dest.mkdir(parents=True, exist_ok=True)
    analysis = json.loads(args.analysis.read_text())
    front = sequence(args.front/'2')
    front_movies = list(args.front.glob('*.mp4'))
    if len(front_movies) != 1:
        raise ValueError('Expected one reference movie for the front sequence timing')
    probe = json.loads(subprocess.check_output(['ffprobe','-v','error','-select_streams','v:0','-show_entries','stream=r_frame_rate,nb_frames','-of','json',str(front_movies[0])]))['streams'][0]
    numerator, denominator = map(int, probe['r_frame_rate'].split('/'))
    source_fps = numerator/denominator
    if int(probe['nb_frames']) != len(front):
        raise ValueError('Front JPEG and reference movie frame counts differ')
    controls = {name: sequence(args.controls/str(group)) for group, name in MAPPING.items()}
    # Frames 76/77 still contain the camera's settling translation. Frame 78 is
    # neutral and stable, well before the rightward joystick stroke starts.
    controls['right'] = controls['right'][2:]
    measurements = {name: analysis[str(group)][2:] if group == 1 else analysis[str(group)] for group, name in MAPPING.items()}
    boundary = 40  # Source frame 41: open, steady, before extraction begins.
    neutral = image(front[-1])
    neutral_bounds = bounds(neutral)/3
    collection_bounds = bounds(image(front[boundary]))/3
    target_width = 438.5910415649414
    end_scale = target_width/(neutral_bounds[2]-neutral_bounds[0])
    start_scale = target_width/(collection_bounds[2]-collection_bounds[0])
    start_translation = np.array([640, 394.39741373062134]) - (collection_bounds[:2]+collection_bounds[2:])/2*start_scale
    end_translation = np.array([640, 400]) - (neutral_bounds[:2]+neutral_bounds[2:])/2*end_scale
    clips, masks, guidance, report = {}, {}, {}, {'mapping': MAPPING, 'removedRightFrames': [76,77], 'sourceFrames': {}, 'fps': FPS}
    intro, intro_masks, collection_frames = [], [], []
    neutral_path = dest/'neutral.png'
    transform(neutral, end_scale, end_translation, neutral.size).save(neutral_path)
    neutral_mask = switch_mask(neutral, end_scale, end_translation)
    for i, path in enumerate(front):
        t = min(max((i-boundary)/(78-boundary), 0), 1)
        ease = t*t*t*(t*(t*6-15)+10)
        scale = start_scale+(end_scale-start_scale)*ease
        translation = start_translation+(end_translation-start_translation)*ease
        source = image(path)
        rendered = transform(source, scale, translation, source.size)
        output = dest/'frames'/'intro'/f'{i:04d}.png'
        output.parent.mkdir(parents=True, exist_ok=True)
        # Hold the front sequence's own endpoint only within the intro.
        if i >= 78:
            output.hardlink_to(neutral_path)
        else:
            rendered.save(output)
        intro.append(output)
        intro_masks.append(neutral_mask if i >= 78 else switch_mask(source, scale, translation))
        if i <= boundary:
            b = bounds(rendered)/2
            center = (b[:2]+b[2:])/2
            collection_frames.append({'frame': i+1, 'timeSeconds': i/FPS, 'bounds': [*b[:2], *(b[2:]-b[:2])], 'center': center.tolist()})
        if i % 20 == 0:
            print(f'front {i+1}/{len(front)}', flush=True)
    last_center = collection_frames[-1]['center']
    for frame in collection_frames:
        frame['compensationToEndCenter'] = (np.array(last_center)-frame['center']).tolist()
    # Preserve the reference's real-time duration (front movie 30fps, actions
    # 25fps), rather than accidentally slowing the front sequence by 20%.
    indices = [min(round(i*source_fps/FPS),len(front)-1) for i in range(round(len(front)*FPS/source_fps))]
    output_boundary = next(i for i,source_index in enumerate(indices) if source_index >= boundary)
    if indices[output_boundary] != boundary:
        raise ValueError('The shared resting boundary is absent from the output timeline')
    intro = [intro[i] for i in indices]
    intro_masks = [intro_masks[i] for i in indices]
    collection_frames = [collection_frames[i] for i in indices[:output_boundary+1]]
    for i, frame in enumerate(collection_frames):
        frame['frame'], frame['timeSeconds'] = i+1, i/FPS
    clips['collection'], clips['split'] = intro[:output_boundary+1], intro[output_boundary:]
    masks['collection'], masks['split'] = intro_masks[:output_boundary+1], intro_masks[output_boundary:]
    report['frontSourceFPS'] = source_fps
    base = np.asarray(image(controls['left'][0], True)).astype(float)
    cap = ellipse(771, 391, 34, 35)
    control_neutral = image(controls['button1'][-1])
    outlines = {key: key_surface(control_neutral, key) for key in KEYS}
    outlines['joystick'] = cap
    for name, paths in controls.items():
        arrays = [np.asarray(image(p, True)).astype(float) for p in paths]
        if name in KEYS:
            x,y,w,h = KEYS[name]
            raw = [float(np.mean((a[y:y+h,x:x+w]-base[y:y+h,x:x+w])**2)) for a in arrays]
            peak = max(raw)
            if peak < 1:
                raise ValueError(f'No physical button action in {name}')
            amount = np.sqrt(np.clip(np.array(raw)/peak, 0, 1))
            # Smooth measured pressure instead of adding an unrelated glow clock.
            amount = np.convolve(amount, [0.125,0.25,0.25,0.25,0.125], mode='same')
        else:
            axis = 0 if name in ['left','right'] else 1
            travel = np.array([m['capShift'][axis] for m in measurements[name]], dtype=float)
            amount = abs(travel)/max(abs(travel))
        frames, frame_masks, samples = [], [], []
        for i,(path,a) in enumerate(zip(paths,arrays)):
            source = image(path)
            output = dest/'frames'/name/f'{i:04d}.png'
            output.parent.mkdir(parents=True, exist_ok=True)
            is_rest = np.mean(abs(a[315:465,479:848]-base[315:465,479:848])) < 0.05
            # Even resting action frames keep their own material and lighting.
            # Never splice the split movie's endpoint into a controller lesson.
            transform(source,end_scale,end_translation,source.size).save(output)
            frames.append(output)
            frame_masks.append(switch_mask(source,end_scale,end_translation))
            if name in KEYS:
                points = key_surface(source, name)
            else:
                points=np.array(cap)+measurements[name][i]['capShift']
            samples.append({'motion':name,'amount':0 if is_rest else round(float(amount[i]),5), 'points':project(points,end_scale,end_translation)})
        clips[name], masks[name], guidance[name] = frames, frame_masks, samples
        report['sourceFrames'][name] = [p.name for p in paths]
        print(f'prepared {name}: {len(frames)} frames', flush=True)
    for name, actions in [('scroll',['down','up']),('request',['left','right','button2']),('result',['left','right'])]:
        clips[name]=sum([clips[action] for action in actions],[])
        masks[name]=sum([masks[action] for action in actions],[])
        guidance[name]=sum([guidance[action] for action in actions],[])
    exported=dest/'app';exported.mkdir(exist_ok=True)
    controller_poster = None
    for name, frames in clips.items():
        seq=dest/'encode'/name;seq.mkdir(parents=True,exist_ok=True)
        for i,path in enumerate(frames):
            (seq/f'{i:04d}.png').hardlink_to(path)
        subprocess.run(['ffmpeg','-y','-v','error','-framerate',str(FPS),'-i',str(seq/'%04d.png'),'-c:v','libx264','-preset','medium','-crf','16','-pix_fmt','yuv420p','-color_primaries','bt709','-color_trc','bt709','-colorspace','bt709','-movflags','+faststart',str(exported/f'OnboardingMotion-{name}.mp4')],check=True)
        poster=frames[-1]
        Image.open(poster).save(exported/f'OnboardingMotion-{name}.jpg',quality=98,subsampling=0)
        if name not in ('collection', 'split'):
            path = exported/f'OnboardingMotion-{name}.jpg'
            data = path.read_bytes()
            if controller_poster is not None and data != controller_poster:
                raise ValueError(f'{name} does not end on the shared controller rest frame')
            controller_poster = data
            (exported/'OnboardingMotion-controller-rest.jpg').write_bytes(data)
            path.unlink()
        print(f'encoded {name}',flush=True)
    Image.open(intro[0]).save(exported/'OnboardingMotion-collection-start.jpg',quality=98,subsampling=0)
    b=bounds(Image.open(neutral_path))/2
    layout={'sourceSize':[1280,800], 'renderSize':list(SIZE), 'windowPoints':[1280,800], 'fps':FPS,
            'collectionBounds':collection_frames[-1]['bounds'], 'controllerBounds':[*b[:2],*(b[2:]-b[:2])], 'collectionFrames':collection_frames,
            'source':'User supplied front/control JPEG sequences, 2026-10-09', 'cameraMotion':'continuous scale fit to existing teaching slots',
            'frontSourceFPS':source_fps}
    # Measured on the front resting frame, including its perspective (not the
    # top-down controller outlines pasted over the screen).
    collection_outlines = {
        'button3': [[423,503],[506,503],[506,557],[422,557]],
        'button2': [[509,503],[592,503],[592,557],[508,557]],
        'button1': [[594,503],[677,503],[677,557],[594,557]],
        'joystick': ellipse(770.5,537.5,48,17.5)}
    for filename,data in [('layout',layout),('guidance',{'controller':{k:project(v,end_scale,end_translation) for k,v in outlines.items()},'collection':collection_outlines}),('guidance-frames',guidance),('switch-mask',masks)]:
        (exported/f'OnboardingMotion-{filename}.json').write_text(json.dumps(data,separators=(',',':'),ensure_ascii=False)+'\n')
    report['exports']={p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in exported.iterdir()}
    (dest/'import-report.json').write_text(json.dumps(report,indent=2,ensure_ascii=False)+'\n')


if __name__ == '__main__':
    main()
