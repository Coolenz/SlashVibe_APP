"""Render the supplied Blender master at the macOS window's 2x backing size.

Blender -b MASTER.blend --python Scripts/render_onboarding_blender.py -- --output DIR
Original blend files are never overwritten. All clips share camera, light, model
and color management; posters are exact frames from the rendered PNG sequence.
"""
import argparse
import hashlib
import json
import math
from pathlib import Path
import shutil
import subprocess
import sys

import bpy
from bpy_extras.object_utils import world_to_camera_view
from mathutils import Vector

PARSER = argparse.ArgumentParser()
PARSER.add_argument('--output', required=True)
PARSER.add_argument('--stage', choices=['all', 'intro', 'actions', 'sample', 'lighting-check', 'action-sample'], default='all')
PARSER.add_argument('--samples', type=int, default=128)
PARSER.add_argument('--look', choices=['fine-plated-reflection', 'reference-soft-touch', 'original-softlight', 'studio'], default='reference-soft-touch')
PARSER.add_argument('--screen', choices=['black-center', 'original'], default='black-center')
ARGS = PARSER.parse_args(sys.argv[sys.argv.index('--') + 1:])
OUT = Path(ARGS.output).resolve()
OUT.mkdir(parents=True, exist_ok=True)
SOURCE = Path(bpy.data.filepath)
SCENE = bpy.context.scene
FFMPEG = '/opt/homebrew/bin/ffmpeg'
FPS = 25
END = 152
BOUNDARY = 33
ICONS = [['43D715EB'], ['09FBDF24'], ['D88E0F56', '49CCDF13', 'A5FDF913', 'BF9B6147', '4E22E091']]
CAPS = ['B544B805', 'D094FF85', 'E9A6D916']
WORDMARKS = ['41C0C5DB','73DE81C8','F9156EC5','19573F82','0AEBB50D','829E741A','B622739C','30073D23','6A4CEFDB','F96131DA','59CDE11E','02238020']

def close_speaker_opening():
    grille = bpy.data.objects['Default(668176A4-B082-42F0-AE56-8B4C60133305)']
    original = grille.data
    # Clip each original face with its CAD corner normals intact. Generic BMesh
    # conversions discard those split normals and alter the approved reflections.
    original_normals = [n.vector.copy() for n in original.corner_normals]
    vertices=[]; faces=[]; normals=[]; smooth=[]; materials=[]; indices={}
    def vertex_id(co):
        key=tuple(round(v,7) for v in co)
        if key not in indices: indices[key]=len(vertices);vertices.append(tuple(co))
        return indices[key]
    def add_face(corners, poly, mirrored):
        if mirrored:
            corners=[(Vector((-co.x,co.y,co.z)),Vector((-n.x,n.y,n.z))) for co,n in reversed(corners)]
        ids=[vertex_id(co) for co,n in corners]
        if len(set(ids))<3:return
        faces.append(ids);normals.extend([tuple(n) for co,n in corners])
        smooth.append(poly.use_smooth);materials.append(poly.material_index)
    for poly in original.polygons:
        corners=[(original.vertices[original.loops[i].vertex_index].co.copy(),original_normals[i]) for i in poly.loop_indices]
        clipped=[]
        for i,(co,n) in enumerate(corners):
            before,bn=corners[i-1]
            inside=co.x<=0; was_inside=before.x<=0
            if inside!=was_inside:
                t=-before.x/(co.x-before.x)
                point=before.lerp(co,t);point.x=0
                clipped.append((point,bn.lerp(n,t).normalized()))
            if inside:clipped.append((co,n))
        if len(clipped)>=3:
            add_face(clipped,poly,False)
            if any(abs(co.x)>1e-7 for co,n in clipped):add_face(clipped,poly,True)
    mesh=bpy.data.meshes.new('Grille continuous ribs mirrored from left')
    mesh.from_pydata(vertices,[],faces)
    for material in original.materials:mesh.materials.append(material)
    for i,poly in enumerate(mesh.polygons):poly.use_smooth=smooth[i];poly.material_index=materials[i]
    mesh.update()
    mesh.normals_split_custom_set(normals)
    grille.data=mesh
    from mathutils.kdtree import KDTree
    tree=KDTree(len(mesh.vertices))
    for v in mesh.vertices:tree.insert(v.co,v.index)
    tree.balance()
    error=max(tree.find(Vector((-v.co.x,v.co.y,v.co.z)))[2] for v in mesh.vertices)
    assert error < 0.0001,error
    (OUT/'grille-geometry-verification.json').write_text(json.dumps({
        'object':grille.name,'originalVertexCount':len(original.vertices),'newVertexCount':len(mesh.vertices),
        'maxMirrorErrorLocalMM':error,'method':'face clipping at X0; original left CAD corner normals; mirrored right rib geometry and normals',
        'materials':[m.name for m in mesh.materials]},indent=2))

def configure():
    # Never apply this production setup twice to an already derived scene.
    if SCENE.get('onboardingRenderConfigured') or 'Studio Base Fill' in bpy.data.objects:
        raise RuntimeError('Use the original Onboarding_Master.blend, not a derived production scene')
    SCENE['onboardingRenderConfigured'] = True
    SCENE.render.engine = 'CYCLES'
    SCENE.cycles.samples = ARGS.samples
    SCENE.cycles.use_denoising = True
    SCENE.cycles.adaptive_threshold = .02
    SCENE.cycles.seed = 0
    SCENE.cycles.use_animated_seed = False
    prefs = bpy.context.preferences.addons['cycles'].preferences
    prefs.compute_device_type = 'METAL'
    prefs.get_devices()
    if not any(d.type == 'METAL' for d in prefs.devices):
        raise RuntimeError('Metal GPU unavailable; choose render hardware explicitly')
    for device in prefs.devices:
        device.use = device.type == 'METAL'
    SCENE.cycles.device = 'GPU'
    SCENE.render.use_persistent_data = True
    SCENE.render.resolution_x = 2560
    SCENE.render.resolution_y = 1600
    SCENE.render.resolution_percentage = 100
    SCENE.render.fps = FPS
    SCENE.render.image_settings.file_format = 'PNG'
    SCENE.render.image_settings.color_mode = 'RGB'
    SCENE.render.film_transparent = False
    SCENE.render.use_compositing = False
    SCENE.render.use_sequencer = False
    SCENE.view_settings.view_transform = 'AgX'
    SCENE.view_settings.look = 'AgX - Medium High Contrast'
    SCENE.camera.data.dof.use_dof = False
    if ARGS.look in ['original-softlight', 'reference-soft-touch', 'fine-plated-reflection']: soften_original_lighting()
    if ARGS.screen == 'black-center': configure_black_screen()
    if ARGS.look in ['original-softlight', 'reference-soft-touch', 'fine-plated-reflection']: configure_grille_lighting()
    if ARGS.look in ['reference-soft-touch', 'fine-plated-reflection']: configure_reference_finish()
    if ARGS.look == 'fine-plated-reflection': configure_granular_plating()
    # User-specified brand green on the physical micro-switch, not an indicator light.
    switch = bpy.data.materials['Indicator green']
    shader = next(n for n in switch.node_tree.nodes if n.type == 'BSDF_PRINCIPLED')
    shader.inputs['Base Color'].default_value = (0.16826940018969075, 1, 0.06301001765316767, 1)  # Scene-linear encoding of user brand sRGB #72FF47.
    shader.inputs['Specular IOR Level'].default_value = .18
    shader.inputs['Emission Strength'].default_value = 0

    # Keep existing embossed wordmark geometry; make it legible on its front face.
    for obj in SCENE.objects:
        if obj.type == 'MESH' and any(token in obj.name for token in WORDMARKS):
            obj.data.materials.clear()
            obj.data.materials.append(bpy.data.materials['Icons white'])


def configure_black_screen():
    material = bpy.data.materials['Live screen from reference']
    screen = next(o for o in SCENE.objects if o.type == 'MESH'
                  and any(s.material == material for s in o.material_slots))
    tree = material.node_tree
    glass = next(n for n in tree.nodes if n.type == 'BSDF_PRINCIPLED')
    destinations = [link.to_socket for link in glass.outputs['BSDF'].links]
    black = tree.nodes.new('ShaderNodeEmission')
    black.name = 'Unlit black display'
    black.inputs['Color'].default_value = (0, 0, 0, 1)
    black.inputs['Strength'].default_value = 1
    coordinates = tree.nodes.new('ShaderNodeTexCoord')
    split = tree.nodes.new('ShaderNodeSeparateXYZ')
    tree.links.new(coordinates.outputs['UV'], split.inputs[0])
    edges = []
    for axis, start, end, low, high in [('X', 0, .010, 1, 0), ('X', .990, 1, 0, 1),
                                       ('Y', 0, .015, 1, 0), ('Y', .985, 1, 0, 1)]:
        node = tree.nodes.new('ShaderNodeMapRange')
        node.interpolation_type = 'SMOOTHERSTEP'
        node.clamp = True
        node.inputs['From Min'].default_value = start
        node.inputs['From Max'].default_value = end
        node.inputs['To Min'].default_value = low
        node.inputs['To Max'].default_value = high
        tree.links.new(split.outputs[axis], node.inputs['Value'])
        edges.append(node.outputs['Result'])
    edge = edges[0]
    for socket in edges[1:]:
        node = tree.nodes.new('ShaderNodeMath')
        node.operation = 'MAXIMUM'
        tree.links.new(edge, node.inputs[0])
        tree.links.new(socket, node.inputs[1])
        edge = node.outputs[0]
    surface = tree.nodes.new('ShaderNodeMixShader')
    surface.name = 'Black display with glass perimeter'
    tree.links.new(edge, surface.inputs[0])
    tree.links.new(black.outputs[0], surface.inputs[1])
    tree.links.new(glass.outputs['BSDF'], surface.inputs[2])
    for destination in destinations: tree.links.new(surface.outputs[0], destination)
    # Flag the body lights off the display; a centred softbox only lights its
    # glass perimeter. Body materials and lighting remain exactly as reviewed.
    body_receivers = bpy.data.collections.new('Body light receivers')
    for obj in SCENE.objects:
        if obj.type == 'MESH' and obj != screen: body_receivers.objects.link(obj)
    for obj in SCENE.objects:
        if obj.type == 'LIGHT': obj.light_linking.receiver_collection = body_receivers
    screen_receivers = bpy.data.collections.new('Display light receivers')
    screen_receivers.objects.link(screen)
    light = bpy.data.lights.new('Display centred softbox', 'AREA')
    light.energy = .12
    light.size = .20
    lamp = bpy.data.objects.new('Display centred softbox', light)
    SCENE.collection.objects.link(lamp)
    lamp.light_linking.receiver_collection = screen_receivers
    SCENE.frame_set(BOUNDARY)
    bpy.context.view_layer.update()
    points = [screen.matrix_world @ Vector(c) for c in screen.bound_box]
    target = Vector(tuple((min(v[i] for v in points)+max(v[i] for v in points))/2 for i in range(3)))
    lamp.location = target + (SCENE.camera.location-target).normalized()*.24
    lamp.rotation_euler = (target-lamp.location).to_track_quat('-Z', 'Y').to_euler()
    bpy.context.view_layer.update()
    reparent(lamp, screen.parent)


def configure_grille_lighting():
    grille = bpy.data.objects['Default(668176A4-B082-42F0-AE56-8B4C60133305)']
    # Keep the existing metal shader. Flag off broad body softboxes, whose
    # reflection washes out the ribs, and illuminate the relief from the front.
    for obj in SCENE.objects:
        if obj.type != 'LIGHT': continue
        receivers = obj.light_linking.receiver_collection
        if receivers is None:
            receivers = bpy.data.collections.new('Body without grille receivers')
            for mesh in SCENE.objects:
                if mesh.type == 'MESH' and mesh != grille: receivers.objects.link(mesh)
            obj.light_linking.receiver_collection = receivers
        elif grille.name in receivers.objects:
            receivers.objects.unlink(grille)
    receivers = bpy.data.collections.new('Grille relief receivers')
    receivers.objects.link(grille)
    light = bpy.data.lights.new('Grille raking softbox', 'AREA')
    light.energy = 1.2
    light.shape = 'RECTANGLE'
    light.size = .18
    light.size_y = .10
    lamp = bpy.data.objects.new('Grille raking softbox', light)
    SCENE.collection.objects.link(lamp)
    lamp.light_linking.receiver_collection = receivers
    SCENE.frame_set(BOUNDARY)
    bpy.context.view_layer.update()
    points = [grille.matrix_world @ Vector(c) for c in grille.bound_box]
    target = Vector(tuple((min(v[i] for v in points)+max(v[i] for v in points))/2 for i in range(3)))
    lamp.location = target + Vector((-.035, -.14, .085))
    lamp.rotation_euler = (target-lamp.location).to_track_quat('-Z', 'Y').to_euler()
    bpy.context.view_layer.update()
    reparent(lamp, grille.parent)


def soften_original_lighting():
    # User prefers the first render's materials. Leave every shader untouched;
    # only reduce concentrated light reflections and reveal the lower front wall.
    for name, energy, size in [('Studio Key', 1.10, .22),
                               ('Studio Fill', .56, .22),
                               ('Studio Rim', .90, .26)]:
        light = bpy.data.objects[name].data
        light.energy = energy
        light.size = size
    light = bpy.data.lights.new('Studio Base Fill', 'AREA')
    light.energy = .22
    light.shape = 'RECTANGLE'
    light.size = .22
    light.size_y = .08
    lamp = bpy.data.objects.new('Studio Base Fill', light)
    SCENE.collection.objects.link(lamp)
    SCENE.frame_set(BOUNDARY)
    bpy.context.view_layer.update()
    controls = [o for o in bpy.data.objects['Control_Extraction'].children_recursive if o.type == 'MESH']
    points = [o.matrix_world @ Vector(c) for o in controls for c in o.bound_box]
    target = Vector(((min(v.x for v in points)+max(v.x for v in points))/2,
                     min(v.y for v in points), .006))
    lamp.location = target + Vector((-.08, -.14, -.002))
    lamp.rotation_euler = (target-lamp.location).to_track_quat('-Z', 'Y').to_euler()
    bpy.context.view_layer.update()
    reparent(lamp, bpy.data.objects['Control_Extraction'])


def configure_reference_finish():
    # Explicit physical part mapping: the former Control graphite material was
    # shared by enclosure, fasteners, joystick and hidden key mechanisms.
    SCENE.frame_set(BOUNDARY)
    bpy.context.view_layer.update()
    for name, energy, size in [('Studio Key', 1.10, .22), ('Studio Fill', .48, .22), ('Studio Rim', 1.10, .16)]:
        light = bpy.data.objects[name].data
        light.energy, light.size = energy, size
    lamp = bpy.data.objects['Studio Base Fill']
    lamp.data.energy = .60
    lamp.data.size = .28
    lamp.data.size_y = .10
    world = lamp.matrix_world.copy()
    world.translation = Vector((-.055, -.19, .018))
    lamp.matrix_world = world
    lamp.rotation_euler = (Vector((-.035, -.06, .012)) - lamp.matrix_world.translation).to_track_quat('-Z', 'Y').to_euler()
    matte = bpy.data.materials.new('Reference black soft-touch enclosure')
    matte.use_nodes = True
    tree = matte.node_tree
    shader = next(n for n in tree.nodes if n.type == 'BSDF_PRINCIPLED')
    shader.inputs['Base Color'].default_value = (.0035, .0035, .0035, 1)
    shader.inputs['Metallic'].default_value = 0
    shader.inputs['Specular IOR Level'].default_value = .12
    position = tree.nodes.new('ShaderNodeTexCoord')
    noise = tree.nodes.new('ShaderNodeTexNoise')
    # Imported CAD object coordinates are millimetres; keep grain fixed to parts.
    noise.inputs['Scale'].default_value = 3.5
    noise.inputs['Detail'].default_value = 2
    tree.links.new(position.outputs['Object'], noise.inputs['Vector'])
    roughness = tree.nodes.new('ShaderNodeMapRange')
    roughness.inputs['To Min'].default_value = .65
    roughness.inputs['To Max'].default_value = .76
    tree.links.new(noise.outputs['Fac'], roughness.inputs['Value'])
    tree.links.new(roughness.outputs['Result'], shader.inputs['Roughness'])
    bump = tree.nodes.new('ShaderNodeBump')
    bump.inputs['Strength'].default_value = .3
    bump.inputs['Distance'].default_value = .000035
    tree.links.new(noise.outputs['Fac'], bump.inputs['Height'])
    tree.links.new(bump.outputs['Normal'], shader.inputs['Normal'])
    black_parts = ['CFEE75BE', '7F34A894', '57844EE2', '7B57EC9F', 'FF16A8BF', '4D9E37CD']
    receivers = bpy.data.collections.new('Reference black enclosure fill receivers')
    mapping = []
    for obj in SCENE.objects:
        if obj.type == 'MESH' and (obj.name == 'Joystick' or any(token in obj.name for token in black_parts)):
            obj.data.materials.clear()
            obj.data.materials.append(matte)
            receivers.objects.link(obj)
            mapping.append({'object': obj.name, 'material': matte.name})
    # The thumb contact pad has a little more broad reflection to show its dimples.
    rubber = matte.copy()
    rubber.name = 'Reference black thumb pad'
    node = next(n for n in rubber.node_tree.nodes if n.type == 'BSDF_PRINCIPLED')
    node.inputs['Specular IOR Level'].default_value = .19
    ramp = next(n for n in rubber.node_tree.nodes if n.type == 'MAP_RANGE')
    ramp.inputs['To Min'].default_value = .58
    ramp.inputs['To Max'].default_value = .70
    bpy.data.objects['Joystick'].data.materials.clear()
    bpy.data.objects['Joystick'].data.materials.append(rubber)
    mapping.append({'object': 'Joystick', 'material': rubber.name})
    lamp.light_linking.receiver_collection = receivers
    # The moulded circular well has a smoother inner finish than the outer grip.
    bowl = matte.copy()
    bowl.name = 'Reference black joystick well'
    node = next(n for n in bowl.node_tree.nodes if n.type == 'BSDF_PRINCIPLED')
    node.inputs['Specular IOR Level'].default_value = .38
    ramp = next(n for n in bowl.node_tree.nodes if n.type == 'MAP_RANGE')
    ramp.inputs['To Min'].default_value = .30
    ramp.inputs['To Max'].default_value = .42
    obj = bpy.data.objects['Default(57844EE2-C69A-4FE8-9266-3F79F24E06A6)']
    joy = bpy.data.objects['Joystick']
    center = sum((Vector(c) for c in joy.bound_box), Vector())/8
    local = obj.matrix_world.inverted() @ (joy.matrix_world @ center)
    obj.data.materials.append(bowl)
    assigned = 0
    for poly in obj.data.polygons:
        delta = poly.center - local
        if math.hypot(delta.x, delta.y) < 17 and poly.normal.z < .85 and poly.center.z > 5:
            poly.material_index = 1
            assigned += 1
    mapping.append({'object': obj.name, 'material': bowl.name, 'polygons': assigned})
    # Plated aluminium must retain a coherent highlight, unlike the handgrip.
    for name, color, roughness in [('Rear graphite anodized', .085, .23), ('Key graphite satin', .065, .36)]:
        material = bpy.data.materials[name]
        node = next(n for n in material.node_tree.nodes if n.type == 'BSDF_PRINCIPLED')
        node.inputs['Base Color'].default_value = (color, color, color, 1)
        node.inputs['Metallic'].default_value = .95
        node.inputs['Roughness'].default_value = roughness
        mapping.append({'material': name, 'finish': 'plated aluminium', 'metallic': .95, 'roughness': roughness})
    # A close, broad strip creates a continuous reflected gradient on key tops.
    # It is linked only to aluminium keycaps, never to the black handgrip.
    cap_objects = [obj for obj in SCENE.objects if obj.type == 'MESH' and any(token in obj.name for token in CAPS)]
    # Remove broad front softboxes from keycaps: they made the entire lower bevel white.
    for name in ['Studio Key', 'Studio Fill']:
        lamp = bpy.data.objects[name]
        old = lamp.light_linking.receiver_collection
        receivers = bpy.data.collections.new(name + ' excluding keycaps')
        for obj in old.objects:
            if obj not in cap_objects: receivers.objects.link(obj)
        lamp.light_linking.receiver_collection = receivers
    cap_receivers = bpy.data.collections.new('Reference plated keycap receivers')
    for obj in cap_objects: cap_receivers.objects.link(obj)
    points = [obj.matrix_world @ Vector(c) for obj in cap_objects for c in obj.bound_box]
    target = Vector(tuple((min(v[i] for v in points) + max(v[i] for v in points))/2 for i in range(3)))
    light = bpy.data.lights.new('Keycap reflected strip', 'AREA')
    light.energy = .15
    light.shape = 'RECTANGLE'
    light.size = .16
    light.size_y = .045
    strip = bpy.data.objects.new('Keycap reflected strip', light)
    SCENE.collection.objects.link(strip)
    strip.location = target + Vector((-.035, .02, .07))
    strip.rotation_euler = (target - strip.location).to_track_quat('-Z', 'Y').to_euler()
    strip.light_linking.receiver_collection = cap_receivers
    bpy.context.view_layer.update()
    reparent(strip, bpy.data.objects['Control_Extraction'])
    grille = bpy.data.objects['Default(668176A4-B082-42F0-AE56-8B4C60133305)']
    finish = bpy.data.materials['Rear graphite anodized'].copy()
    finish.name = 'Reference grille plated relief'
    node = next(n for n in finish.node_tree.nodes if n.type == 'BSDF_PRINCIPLED')
    node.inputs['Roughness'].default_value = .34
    node.inputs['Metallic'].default_value = .85
    grille.data.materials.clear()
    grille.data.materials.append(finish)
    mapping.append({'object': grille.name, 'material': finish.name})
    bpy.data.objects['Grille raking softbox'].data.energy = 3.6
    (OUT/'material-mapping.json').write_text(json.dumps(mapping, indent=2))


def configure_granular_plating():
    """Candidate finish: fine plated reflection, with no physical surface grain.

    CAD object coordinates are millimetres. Grain stays attached to each part;
    no world-space swimming during extraction or button movement.
    """
    finishes = ['Rear graphite anodized', 'Key graphite satin', 'Reference grille plated relief']
    audit = {'status': 'candidate-not-approved', 'materials': [], 'lights': []}
    for name in finishes:
        material = bpy.data.materials[name]
        tree = material.node_tree
        shader = next(n for n in tree.nodes if n.type == 'BSDF_PRINCIPLED')
        shader.inputs['Metallic'].default_value = 1.0
        coordinates = tree.nodes.new('ShaderNodeTexCoord')
        grain = tree.nodes.new('ShaderNodeTexNoise')
        grain.name = 'Fine plated reflection variation (object mm)'
        grain.inputs['Scale'].default_value = 8.0
        grain.inputs['Detail'].default_value = 2.0
        grain.inputs['Roughness'].default_value = .65
        tree.links.new(coordinates.outputs['Object'], grain.inputs['Vector'])
        roughness = tree.nodes.new('ShaderNodeMapRange')
        roughness.inputs['To Min'].default_value = .38 if name == 'Key graphite satin' else .21
        roughness.inputs['To Max'].default_value = .42 if name == 'Key graphite satin' else .24
        if name == 'Key graphite satin':
            shader.inputs['Base Color'].default_value = (.16, .16, .16, 1)
        tree.links.new(grain.outputs['Fac'], roughness.inputs['Value'])
        tree.links.new(roughness.outputs['Result'], shader.inputs['Roughness'])
        # Plating's perceived fine grain is an optical finish, not sandblasting.
        # Keep normals flat: no bump, displacement, geometry or colour speckles.
        for link in list(shader.inputs['Normal'].links):
            tree.links.remove(link)
        audit['materials'].append({'name': name, 'metallic': 1, 'roughnessRange': [roughness.inputs['To Min'].default_value, roughness.inputs['To Max'].default_value],
                                   'variationNominalMM': .125, 'bump': False, 'displacement': False})
    SCENE.frame_set(BOUNDARY)
    bpy.context.view_layer.update()
    # Large physical emitters, placed farther away: broad reflection with a
    # legible edge, rather than a small near-field patch flooding the key tops.
    for name, energy in [('Studio Key', 4.4), ('Studio Fill', 1.6), ('Studio Rim', 3.6)]:
        lamp = bpy.data.objects[name]
        lamp.data.shape = 'RECTANGLE'
        lamp.data.size = .48
        lamp.data.size_y = .40
        lamp.data.energy = energy
    strip = bpy.data.objects['Keycap reflected strip']
    caps = [o for o in SCENE.objects if o.type == 'MESH' and any(t in o.name for t in CAPS)]
    # Keycaps share one reflection source; the large rim otherwise flattens
    # their surfaces to grey and obscures the plated gradient.
    rim = bpy.data.objects['Studio Rim']
    old = rim.light_linking.receiver_collection
    receivers = bpy.data.collections.new('Large rim excluding plated keycaps')
    for obj in (old.objects if old else SCENE.objects):
        if obj.type == 'MESH' and obj not in caps:
            receivers.objects.link(obj)
    rim.light_linking.receiver_collection = receivers
    cap_rim = rim.copy()
    cap_rim.data = rim.data.copy()
    cap_rim.name = 'Plated keycap gentle rim'
    SCENE.collection.objects.link(cap_rim)
    cap_rim.data.energy = .20
    cap_receivers = bpy.data.collections.new('Plated keycap gentle rim receivers')
    for obj in caps:
        cap_receivers.objects.link(obj)
    cap_rim.light_linking.receiver_collection = cap_receivers
    points = [o.matrix_world @ Vector(c) for o in caps for c in o.bound_box]
    target = Vector(tuple((min(v[i] for v in points)+max(v[i] for v in points))/2 for i in range(3)))
    world = strip.matrix_world.copy()
    world.translation = target + Vector((0, .02, .50))
    strip.matrix_world = world
    strip.rotation_euler = (target-strip.matrix_world.translation).to_track_quat('-Z', 'Y').to_euler()
    strip.data.size, strip.data.size_y, strip.data.energy = .80, .60, .65
    # The supplied front-view animation has a broad grey-silver reflection
    # across key tops, not only a bright bevel. Illuminate their reflected
    # grazing direction separately so the black grip does not wash out.
    front_data = bpy.data.lights.new('Plated keycap front reflection', 'AREA')
    front_data.shape = 'RECTANGLE'
    front_data.size, front_data.size_y = .80, .60
    front_data.energy = 8.0
    front = bpy.data.objects.new('Plated keycap front reflection', front_data)
    SCENE.collection.objects.link(front)
    view_direction = (SCENE.camera.matrix_world.translation-target).normalized()
    cap = caps[0]
    normals = [(poly.area, (cap.matrix_world.to_3x3().inverted().transposed() @ poly.normal).normalized())
               for poly in cap.data.polygons]
    normal = max((pair for pair in normals if pair[1].dot(view_direction) > 0), key=lambda pair: pair[0])[1]
    reflection_direction = (2*normal.dot(view_direction)*normal-view_direction).normalized()
    front.location = target + reflection_direction*.48
    audit['frontReflectionDirection'] = list(reflection_direction)
    front.rotation_euler = (target-front.location).to_track_quat('-Z', 'Y').to_euler()
    front.light_linking.receiver_collection = cap_receivers
    # Product-studio reflection card: keep the raised display from casting
    # unequal shadows across the three key tops; key self-shadowing remains.
    front.light_linking.blocker_collection = cap_receivers
    bpy.context.view_layer.update()
    reparent(front, bpy.data.objects['Control_Extraction'])
    # Retain v16 black-grip and base-fill materials; metal changes reflection only.
    for name in ['Studio Key', 'Studio Fill', 'Studio Rim', 'Keycap reflected strip', 'Plated keycap gentle rim', 'Plated keycap front reflection']:
        lamp = bpy.data.objects[name]
        audit['lights'].append({'name': name, 'sizeM': [lamp.data.size, lamp.data.size_y],
                                'energyW': lamp.data.energy})
    (OUT/'granular-finish.json').write_text(json.dumps(audit, indent=2))


def perspective_finish():
    camera = SCENE.camera
    controls = [o for o in bpy.data.objects['Control_Extraction'].children_recursive if o.type == 'MESH']
    original = []
    for frame in range(1, END+1):
        SCENE.frame_set(frame)
        bpy.context.view_layer.update()
        original.append((frame,camera.location.copy(),camera.rotation_euler.copy(),camera.data.lens))
    for frame,location,rotation,lens in original:
        SCENE.frame_set(frame)
        bpy.context.view_layer.update()
        camera.location = location
        camera.rotation_euler = rotation
        camera.data.lens = lens
        if frame < 70:
            camera.keyframe_insert('location', frame=frame)
            camera.keyframe_insert('rotation_euler', frame=frame)
            camera.data.keyframe_insert('lens', frame=frame)
            continue
        points = [o.matrix_world @ Vector(c) for o in controls for c in o.bound_box]
        target = Vector(tuple((min(v[i] for v in points)+max(v[i] for v in points))/2 for i in range(3)))
        amount = (frame-70)/(END-70)
        amount = amount**3*(amount*(amount*6-15)+10)
        tilt = math.radians(5)
        distance = (location-target).length
        desired = target + Vector((0,-math.sin(tilt)*distance,math.cos(tilt)*distance))
        camera.location = location.lerp(desired,amount)
        camera.rotation_euler = (rotation.x*(1-amount)+tilt*amount,rotation.y*(1-amount),rotation.z*(1-amount))
        camera.data.lens = lens
        bpy.context.view_layer.update()
        # Ease framing corrections with the orbit. Applying centering at full
        # strength on frame 70 used to cause a 118pt jump despite eased rotation.
        box = projected_bounds(controls)
        width_correction = (493.415/1440*1280)/box[2]
        camera.data.lens *= 1 + (width_correction - 1)*amount
        bpy.context.view_layer.update()
        box = projected_bounds(controls)
        right = camera.matrix_world.to_quaternion() @ Vector((1,0,0))
        up = camera.matrix_world.to_quaternion() @ Vector((0,1,0))
        span = distance*camera.data.sensor_width/camera.data.lens
        camera.location += right*((box[0]+box[2]/2)/1280-.5)*span*amount
        camera.location += up*(.5-(box[1]+box[3]/2)/800)*span/1.6*amount
        camera.keyframe_insert('location',frame=frame)
        camera.keyframe_insert('rotation_euler',frame=frame)
        camera.data.keyframe_insert('lens',frame=frame)
    # Bake every sampled camera pose. Original Bezier handles must not change
    # the lead-in when the later orbit keys are inserted.
    for owner in (camera, camera.data):
        animation = owner.animation_data
        for layer in animation.action.layers:
            for strip in layer.strips:
                for bag in strip.channelbags:
                    for curve in bag.fcurves:
                        for key in curve.keyframe_points:
                            key.interpolation = 'LINEAR'


def projected_bounds(objects):
    bpy.context.view_layer.update()
    points = [world_to_camera_view(SCENE, SCENE.camera, obj.matrix_world @ Vector(c))
              for obj in objects if obj.type == 'MESH' and not obj.hide_render for c in obj.bound_box]
    # Geometry metadata uses logical 1280×800 coordinates, independent of 2x PNGs.
    left, right = min(v.x for v in points)*1280, max(v.x for v in points)*1280
    top, bottom = (1-max(v.y for v in points))*800, (1-min(v.y for v in points))*800
    return [left, top, right-left, bottom-top]



def validate_camera_continuity():
    controls = [o for o in bpy.data.objects['Control_Extraction'].children_recursive if o.type == 'MESH']
    frames = []
    for frame in range(1, END+1):
        SCENE.frame_set(frame)
        box = projected_bounds(controls)
        frames.append({'frame': frame, 'bounds': box,
                       'center': [box[0]+box[2]/2, box[1]+box[3]/2],
                       'lens': SCENE.camera.data.lens})
    velocity = [(b['center'][0]-a['center'][0], b['center'][1]-a['center'][1])
                for a, b in zip(frames, frames[1:])]
    max_step = max(math.hypot(*v) for v in velocity)
    max_acceleration = max(math.hypot(b[0]-a[0], b[1]-a[1])
                           for a, b in zip(velocity, velocity[1:]))
    max_width_step = max(abs(b['bounds'][2]-a['bounds'][2])
                         for a, b in zip(frames, frames[1:]))
    report = {'maxCenterStepPt': max_step, 'maxCenterAccelerationPt': max_acceleration,
              'maxWidthStepPt': max_width_step, 'frames': frames}
    (OUT/'camera-continuity.json').write_text(json.dumps(report, indent=2))
    if max_step > 8 or max_acceleration > 1 or max_width_step > 1:
        raise RuntimeError(f'Camera continuity failed: step={max_step}, acceleration={max_acceleration}, width={max_width_step}')
    print('CAMERA CONTINUITY PASS', max_step, max_acceleration, max_width_step, flush=True)


def collection_framing():
    meshes = [obj for obj in SCENE.objects if obj.type == 'MESH' and not obj.hide_render]
    frames = []
    for frame in range(1, BOUNDARY + 1):
        SCENE.frame_set(frame)
        box = projected_bounds(meshes)
        frames.append({'frame': frame, 'timeSeconds': (frame - 1) / FPS, 'bounds': box,
                       'center': [box[0] + box[2] / 2, box[1] + box[3] / 2]})
    end = frames[-1]['center']
    for frame in frames:
        frame['compensationToEndCenter'] = [end[i] - frame['center'][i] for i in range(2)]
    return frames


def render(path):
    path.parent.mkdir(parents=True, exist_ok=True)
    SCENE.render.filepath = str(path)
    bpy.ops.render.render(write_still=True)
    print('RENDERED', path, flush=True)


def encode(name, frames, poster_index):
    sequence = OUT / 'sequences' / name
    sequence.mkdir(parents=True, exist_ok=True)
    for index, source in enumerate(frames):
        target = sequence / f'{index:04d}.png'
        if target.exists(): target.unlink()
        target.hardlink_to(source)
    destination = OUT / 'app'
    destination.mkdir(exist_ok=True)
    subprocess.run([FFMPEG,'-y','-loglevel','error','-framerate',str(FPS),'-i',str(sequence/'%04d.png'),
                    '-c:v','libx264','-preset','slow','-crf','16','-pix_fmt','yuv420p',
                    '-color_primaries','bt709','-color_trc','bt709','-colorspace','bt709',
                    '-movflags','+faststart',str(destination/f'OnboardingMotion-{name}.mp4')],check=True)
    subprocess.run([FFMPEG,'-y','-loglevel','error','-i',str(frames[poster_index]),'-q:v','1',
                    str(destination/f'OnboardingMotion-{name}.jpg')],check=True)
    print('ENCODED',name,len(frames),flush=True)


def intro():
    paths = []
    for frame in range(1, END+1):
        SCENE.frame_set(frame)
        path = OUT/'frames'/'intro'/f'{frame:04d}.png'
        if not path.exists(): render(path)
        paths.append(path)
    encode('collection',paths[:BOUNDARY],-1)
    subprocess.run([FFMPEG,'-y','-loglevel','error','-i',str(paths[0]),'-q:v','1',
                    str(OUT/'app'/'OnboardingMotion-collection-start.jpg')],check=True)
    encode('split',paths[BOUNDARY-1:],-1)
    # Review the continuous source timeline without duplicating the shared
    # boundary frame required by the two independently played App clips.
    subprocess.run([FFMPEG, '-y', '-loglevel', 'error', '-framerate', str(FPS),
                    '-start_number', '1', '-i', str(OUT/'frames'/'intro'/'%04d.png'),
                    '-frames:v', str(END), '-c:v', 'libx264', '-preset', 'slow',
                    '-crf', '16', '-pix_fmt', 'yuv420p', '-color_primaries', 'bt709',
                    '-color_trc', 'bt709', '-colorspace', 'bt709', '-movflags', '+faststart',
                    str(OUT/'onboarding-preview.mp4')], check=True)


def reparent(obj, parent):
    world = obj.matrix_world.copy()
    obj.parent = parent
    obj.matrix_world = world


def actions():
    SCENE.frame_set(END)
    bpy.context.view_layer.update()
    control = list(bpy.data.objects['Control_Extraction'].children_recursive)
    # Freeze exactly at the split endpoint. Camera and all visible surfaces are unchanged.
    poses = [(obj,obj.matrix_world.copy()) for obj in SCENE.objects]
    for obj, world in poses:
        obj.animation_data_clear()
        obj.parent = None
        obj.matrix_world = world
    SCENE.camera.data.animation_data_clear()
    for obj in SCENE.objects:
        if obj.type == 'MESH' and obj not in control: obj.hide_render = True
    rigs = []
    # Move the internal stem with its cap; otherwise it pierces the pressed face.
    stem_tokens = ['B1F917DF', '4CDDD7C6', '148B7A86']
    for number, cap in enumerate(CAPS):
        rig = bpy.data.objects.new(f'Onboarding_Key_{number+1}',None)
        SCENE.collection.objects.link(rig)
        cap_object = next(obj for obj in control if cap in obj.name)
        bounds = [cap_object.matrix_world @ Vector(c) for c in cap_object.bound_box]
        rig.location = tuple((min(v[i] for v in bounds)+max(v[i] for v in bounds))/2 for i in range(3))
        bpy.context.view_layer.update()
        for obj in control:
            if cap in obj.name or stem_tokens[number] in obj.name or obj.name == f'Key_{number+1}' or any(token in obj.name for token in ICONS[number]):
                reparent(obj,rig)
        rigs.append(rig)
    joy = bpy.data.objects['Joystick']
    bounds = [joy.matrix_world @ Vector(c) for c in joy.bound_box]
    pivot = bpy.data.objects.new('Onboarding_Joystick_Pivot',None)
    SCENE.collection.objects.link(pivot)
    pivot.location = ((min(v.x for v in bounds)+max(v.x for v in bounds))/2,
                      (min(v.y for v in bounds)+max(v.y for v in bounds))/2,
                      min(v.z for v in bounds))
    bpy.context.view_layer.update()
    reparent(joy,pivot)
    neutral = OUT/'frames'/'intro'/f'{END:04d}.png'
    if not neutral.exists(): render(neutral)
    # The first/last rests are shared, with a smooth 0→1→0 physical stroke.
    order = [0]*5 + list(range(1,11)) + [10]*3 + list(range(9,-1,-1)) + [0]*5
    # CAD rigs are left(cancel), centre(Enter), right(voice). Device key numbers
    # are semantic: button1 voice, button2 Enter, button3 cancel.
    clips = [('button1',2,0,0),('button2',1,0,0),('button3',0,0,0),
             ('up',None,0,1),('down',None,0,-1),('left',None,-1,0),('right',None,1,0)]
    (OUT/'motion-mapping.json').write_text(json.dumps({'button1': {'rigIndex': 2, 'cap': CAPS[2], 'icons': ICONS[2], 'role': 'voice'}, 'button2': {'rigIndex': 1, 'cap': CAPS[1], 'icons': ICONS[1], 'role': 'enter'}, 'button3': {'rigIndex': 0, 'cap': CAPS[0], 'icons': ICONS[0], 'role': 'cancel'}}, indent=2))
    paths_by_name = {}
    for name,key,x,y in clips:
        if ARGS.stage == 'action-sample' and name not in ['button2','up']: continue
        poses = [neutral]
        for index in ([10] if ARGS.stage == 'action-sample' else range(1,11)):
            amount = .5 - .5*math.cos(math.pi*index/10)
            for rig in rigs:
                rig.delta_location.z = 0
                rig.scale = (1,1,1)
            pivot.rotation_euler = (0,0,0)
            pivot.delta_location = (0,0,0)
            if key is not None:
                rigs[key].delta_location.z = -.0012*amount
                rigs[key].scale = (1-.035*amount,)*3  # Uniform shrink about this keycap center; cap and icons descend together.
            else:
                # Directional travel stays parallel to the control face, then returns
                # to the shared neutral frame. 1mm is an illustrative stroke.
                pivot.delta_location = (.001*x*amount, .001*y*amount, 0)
            bpy.context.view_layer.update()
            path = OUT/'frames'/name/f'{index:04d}.png'
            if not path.exists():render(path)
            poses.append(path)
        if ARGS.stage == 'action-sample': continue
        clip = [poses[i] for i in order]
        encode(name,clip,0)
        paths_by_name[name] = clip
    if ARGS.stage == 'action-sample': return
    for name,sequence in [('scroll',['up','down']),('request',['left','right','button2']),('result',['left','right'])]:
        encode(name,[frame for action in sequence for frame in paths_by_name[action]],0)
    for rig in rigs:
        rig.delta_location.z = 0
        rig.scale = (1,1,1)
    pivot.rotation_euler = (0,0,0)
    pivot.delta_location = (0,0,0)
    bpy.ops.wm.save_as_mainfile(filepath=str(OUT/'Onboarding_Actions.blend'))


configure()
close_speaker_opening()
perspective_finish()
validate_camera_continuity()
SCENE.frame_set(BOUNDARY)
all_meshes = [o for o in SCENE.objects if o.type=='MESH' and not o.hide_render]
collection = projected_bounds(all_meshes)
SCENE.frame_set(END)
controller = projected_bounds(bpy.data.objects['Control_Extraction'].children_recursive)
layout = {'sourceSize':[1280,800], 'renderSize':[2560,1600], 'windowPoints':[1280,800],
          'collectionBounds':collection, 'controllerBounds':controller, 'collectionFrames':collection_framing(), 'fps':FPS,
          'source':str(SOURCE),'sourceSHA256':hashlib.sha256(SOURCE.read_bytes()).hexdigest(),
          'samples':ARGS.samples,'look':ARGS.look,'screen':ARGS.screen,
          'grilleLighting':'raking-softbox' if ARGS.look in ['original-softlight', 'reference-soft-touch', 'fine-plated-reflection'] else 'studio',
          'cameraMotion':'continuous-quintic-baked','engine':'Cycles / Metal','viewTransform':'AgX'}
(OUT/'layout.json').write_text(json.dumps(layout,indent=2))
bpy.ops.wm.save_as_mainfile(filepath=str(OUT/'Onboarding_Production.blend'))
if ARGS.stage == 'sample':
    SCENE.frame_set(BOUNDARY);render(OUT/'sample-front-2x.png')
    SCENE.frame_set(END);render(OUT/'sample-controller-2x.png')
elif ARGS.stage == 'lighting-check':
    for frame in [1, 18, BOUNDARY, 75, END]:
        SCENE.frame_set(frame)
        path = OUT/'frames'/'intro'/f'{frame:04d}.png'
        if not path.exists(): render(path)
else:
    if ARGS.stage in ['all','intro']:intro()
    if ARGS.stage in ['all','actions','action-sample']:actions()
print('COMPLETE', ARGS.stage, flush=True)
