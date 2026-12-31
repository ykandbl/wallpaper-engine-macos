//
//  ScriptTransformer.swift
//  Wallpaper Engine for macOS
//
//  Transforms Wallpaper Engine ES modules into JavaScriptCore-compatible
//  closures and provides the shared SceneScript host surface used by them.
//

import Foundation

enum SceneScriptValueKind: String, Equatable {
    case bool
    case number
    case vec2
    case vec3
    case vec4
    case string
}

struct ScriptTransformer {

    static let boneAPINames = [
        "getBoneIndex", "setLocalBoneAngles", "setLocalBoneOrigin",
        "getLocalBoneAngles", "getLocalBoneOrigin", "getBoneCount",
        "getAttachmentIndex", "getAttachmentMatrix", "getAnimationLayer"
    ]

    static let installBoneBindings = #"""
    (function(rigs, laneCount, clipStride) {
      const buffer = new Float32Array(laneCount);
      // A controller may probe a layer which has no skeleton.
      for (const layer of Object.values(globalThis.__sceneLayersById)) {
        layer.getBoneIndex = layer.getAttachmentIndex = () => -1;
        layer.getAttachmentMatrix = layer.getAnimationLayer = () => undefined;
        layer.getBoneCount = layer.getAnimationLayerCount = () => 0;
      }
      let offset = 0;
      for (const rig of rigs) {
        const base = offset, names = rig.names, clips = base + 8 * names.length;
        const attachments = clips + clipStride * rig.layers;
        offset = attachments + 16 * rig.attachments.length;
        const layer = globalThis.__sceneLayersById[String(rig.id)];
        if (!layer) continue;
        const indices = Object.create(null);
        for (let i = 0; i < names.length; ++i) {
          if (indices[names[i]] === undefined) indices[names[i]] = i;
        }
        layer.getAttachmentIndex = name => rig.attachments.indexOf(name);
        layer.getAttachmentMatrix = i => {
          if (!Number.isInteger(i) || i < 0 || i >= rig.attachments.length) return undefined;
          const p = attachments + 16 * i;
          if (buffer[p+15] !== 1) return undefined;
          const world = layer.getTransformMatrix().m, result = new Mat4();
          for (let c = 0; c < 16; c += 4) {
            for (let r = 0; r < 4; ++r) {
              result.m[c+r] = world[r] * buffer[p+c] + world[r+4] * buffer[p+c+1]
                            + world[r+8] * buffer[p+c+2] + world[r+12] * buffer[p+c+3];
            }
          }
          return result;
        };
        layer.getBoneCount = () => names.length;
        layer.getBoneIndex = name => indices[name] === undefined ? -1 : indices[name];
        const valid = i => Number.isInteger(i) && i >= 0 && i < names.length;
        function read(i, lane) {
          if (!valid(i)) return new Vec3(0);
          const p = base + 8 * i + lane;
          return new Vec3(buffer[p], buffer[p + 1], buffer[p + 2]);
        }
        function write(i, lane, v) {
          if (!valid(i) || !v) return;
          const x = Math.fround(v.x), y = Math.fround(v.y), z = Math.fround(v.z);
          if (!Number.isFinite(x) || !Number.isFinite(y) || !Number.isFinite(z)) return;
          const p = base + 8 * i + lane;
          buffer[p] = x; buffer[p+1] = y; buffer[p+2] = z; buffer[p+3] = 1;
        }
        layer.getLocalBoneAngles = i => read(i, 0);
        layer.getLocalBoneOrigin = i => read(i, 4);
        layer.setLocalBoneAngles = (i, v) => write(i, 0, v);
        layer.setLocalBoneOrigin = (i, v) => write(i, 4, v);
        const animations = Array.from({length:rig.layers}, (_, i) => {
          const p = clips + clipStride * i;
          return {
            // Stop clears older seeks; a subsequent setFrame still takes effect.
            play() { buffer[p+2] = buffer[p+2] >= 3 ? 4 : 1; },
            pause() { buffer[p+2] = buffer[p+2] >= 3 ? 3 : 2; },
            stop() { buffer[p+2] = 3; buffer[p+5] = -1; },
            get blend() { return buffer[p]; },
            set blend(value) {
              if (!Number.isFinite(value)) return;
              buffer[p] = Math.min(1, Math.max(0, value));
              buffer[p+1] = 1;
            },
            get rate() { return buffer[p+3]; },
            set rate(value) {
              if (!Number.isFinite(value) || !Number.isFinite(Math.fround(value))) return;
              buffer[p+3] = value;
              buffer[p+4] = 1;
            },
            setFrame(frame) {
              if (!Number.isFinite(frame) || !Number.isFinite(Math.fround(frame))) return;
              buffer[p+5] = Math.max(0, frame);
            }
          };
        });
        layer.getAnimationLayerCount = () => animations.length;
        layer.getAnimationLayer = key => {
          const i = typeof key === "string" ? rig.layerNames.indexOf(key) : key;
          return Number.isInteger(i) && i >= 0 && i < animations.length ? animations[i] : undefined;
        };
      }
      return buffer;
    })
    """#

    /// Shared objects live outside individual script closures. This mirrors the
    /// official runtime contract: top-level variables remain isolated, while
    /// `thisLayer`, `thisScene.getLayer(...)`, `input`, and `shared` refer to
    /// scene-wide state.
    static let hostBootstrap = #"""
    globalThis.__sceneLayersById = {};
    globalThis.__sceneLayersByName = {};
    globalThis.__dirtySceneLayerIds = [];
    globalThis.__nextSyntheticLayerId = -1000000;
    globalThis.__sceneLayerOrder = [];
    globalThis.__nextCreatedLayerId = 1000000;
    globalThis.__sceneStructuralEvents = [];
    globalThis.__currentScriptWorkshopId = '';
    globalThis.__currentScriptLayer = null;
    globalThis.__sceneCtx = globalThis.__sceneCtx || {};
    globalThis.__hostActions = globalThis.__hostActions || [];
    globalThis.__localStorageData = globalThis.__localStorageData || Object.create(null);

    globalThis.__hostVec3 = function(value, fallback) {
      if (value instanceof Vec3) return new Vec3(value);
      if (typeof value === 'string') return new Vec3(value);
      if (typeof value === 'number') return new Vec3(value);
      if (Array.isArray(value)) {
        return new Vec3(Number(value[0] || 0), Number(value[1] || 0), Number(value[2] || 0));
      }
      value = value || fallback || {};
      return new Vec3(Number(value.x || 0), Number(value.y || 0), Number(value.z || 0));
    };

    globalThis.__hostVec2 = function(value) {
      if (value instanceof Vec2) return new Vec2(value);
      if (typeof value === 'string') return new Vec2(value);
      if (typeof value === 'number') return new Vec2(value);
      if (Array.isArray(value)) return new Vec2(Number(value[0] || 0), Number(value[1] || 0));
      value = value || {};
      return new Vec2(Number(value.x || 0), Number(value.y || 0));
    };

    globalThis.__hostVec4 = function(value) {
      if (value instanceof Vec4) return new Vec4(value);
      if (typeof value === 'string') return new Vec4(value);
      if (typeof value === 'number') return new Vec4(value);
      if (Array.isArray(value)) {
        return new Vec4(
          Number(value[0] || 0), Number(value[1] || 0),
          Number(value[2] || 0), Number(value[3] || 0)
        );
      }
      value = value || {};
      return new Vec4(
        Number(value.x || 0), Number(value.y || 0),
        Number(value.z || 0), Number(value.w || 0)
      );
    };

    globalThis.__coerceSceneValue = function(value, kind) {
      if (kind === 'vec3') return globalThis.__hostVec3(value);
      if (kind === 'vec2') return globalThis.__hostVec2(value);
      if (kind === 'vec4') return globalThis.__hostVec4(value);
      if (kind === 'bool') return Boolean(value);
      if (kind === 'number') {
        var number = Number(value);
        return isFinite(number) ? number : 0;
      }
      return value == null ? '' : String(value);
    };

    globalThis.__sceneLayerForSeed = function(seed) {
      seed = seed || {};
      var id = Number(seed.id);
      if (!isFinite(id)) id = 0;
      var key = String(id);
      var existing = globalThis.__sceneLayersById[key];
      if (existing) return existing;

      var values = {
        origin: globalThis.__hostVec3(seed.origin),
        scale: globalThis.__hostVec3(seed.scale || {x:1,y:1,z:1}),
        angles: globalThis.__hostVec3(seed.angles),
        size: globalThis.__hostVec3(seed.size),
        visible: seed.visible !== false,
        alpha: Number(seed.alpha == null ? 1 : seed.alpha),
        color: globalThis.__hostVec3(seed.color || {x:1,y:1,z:1}),
        alignment: String(seed.alignment || ''),
        parallaxDepth: globalThis.__hostVec2(seed.parallaxDepth || seed.parallaxdepth || {x:0,y:0})
      };
      var dirty = {};
      var dirtyLayerQueue = globalThis.__indexedSceneScriptMutationDrainEnabled
        ? globalThis.__dirtySceneLayerIds
        : null;
      Object.defineProperty(dirty, '__queuedForDrain', {
        value: false,
        writable: true,
        enumerable: false,
        configurable: false
      });
      var layer = {
        id: id,
        name: String(seed.name || ''),
        __parentId: seed.parent == null ? null : Number(seed.parent),
        __values: values,
        __dirtyFields: dirty
      };

      function markDirty(name) {
        dirty[name] = true;
        if (dirtyLayerQueue && !dirty.__queuedForDrain) {
          dirty.__queuedForDrain = true;
          dirtyLayerQueue.push(key);
        }
      }
      function trackedVector(name) {
        Object.defineProperty(layer, name, {
          enumerable: true,
          configurable: false,
          get: function(){ return values[name]; },
          set: function(value){
            values[name] = globalThis.__hostVec3(value);
            markDirty(name);
          }
        });
      }
      function trackedVec2(name) {
        Object.defineProperty(layer, name, {
          enumerable: true,
          configurable: false,
          get: function(){ return values[name]; },
          set: function(value){
            values[name] = globalThis.__hostVec2(value);
            markDirty(name);
          }
        });
      }
      function trackedScalar(name, convert) {
        Object.defineProperty(layer, name, {
          enumerable: true,
          configurable: false,
          get: function(){ return values[name]; },
          set: function(value){
            values[name] = convert(value);
            markDirty(name);
          }
        });
      }
      trackedVector('origin');
      trackedVector('scale');
      trackedVector('angles');
      trackedVector('size');
      trackedVector('color');
      trackedVec2('parallaxDepth');
      trackedScalar('visible', Boolean);
      trackedScalar('alpha', Number);
      trackedScalar('alignment', function(value){ return value == null ? '' : String(value); });

      layer.getParent = function() {
        if (layer.__parentId == null) return null;
        return globalThis.__sceneLayersById[String(layer.__parentId)] || null;
      };
      layer.setParent = function(parent) {
        const next = parent ? parent.id : null;
        if (next === layer.__parentId || next === id) return;
        layer.__parentId = next;
        globalThis.__sceneStructuralEvents.push({type:'parent', id:id, parent:next});
      };
      const effects = Array.isArray(seed.effects) ? seed.effects : [];
      const effectHandles = new Map();
      layer.getEffect = function(index) {
        if (typeof index === 'string' && index.length > 0)
          index = effects.findIndex(effect => effect.name === index);
        if (!Number.isInteger(index) || index < 0) return null;
        if (effectHandles.has(index)) return effectHandles.get(index);
        const effect = effects[index];
        let visible = effect ? !!effect.visible : true;
        const materials = new Map();
        const handle = {
          getMaterial(pass) {
            if (!Number.isInteger(pass) || pass < 0 || !effect || !Array.isArray(effect.materials)
                || pass >= effect.materials.length) return null;
            if (materials.has(pass)) return materials.get(pass);
            const values = Object.create(null);
            for (const name of effect.materials[pass]) {
              if (typeof name !== 'string' || name.length > 256) continue;
              let current;
              Object.defineProperty(values, name, {
                enumerable: true,
                get() { return current; },
                set(value) {
                  if (globalThis.__passWrites.length >= 4096) return;
                  let components;
                  if (typeof value === 'number') components = [value];
                  else if (value instanceof Vec4) components = [value.x,value.y,value.z,value.w];
                  else if (value instanceof Vec3) components = [value.x,value.y,value.z];
                  else if (value instanceof Vec2) components = [value.x,value.y];
                  else return;
                  if (!components.every(Number.isFinite)) return;
                  current = value;
                  globalThis.__passWrites.push([id,index,pass,name,components]);
                }
              });
            }
            materials.set(pass, values);
            return values;
          },
          get visible() { return visible; },
          set visible(value) {
            if (!effect || globalThis.__effectWrites.length >= 4096) return;
            visible = !!value;
            globalThis.__effectWrites.push([id,index,null,visible ? 1 : 0]);
          },
          setMaterialProperty(name, value) {
            if (typeof name !== 'string' || name.length > 256 || !Number.isFinite(value)
                || globalThis.__effectWrites.length >= 4096) return;
            globalThis.__effectWrites.push([id,index,name,value]);
          }
        };
        if (effect) effectHandles.set(index, handle);
        return handle;
      };
      layer.getTransformMatrix = function() {
        var chain = [];
        var current = layer;
        var visited = {};
        while (current && chain.length < 64 && !visited[String(current.id)]) {
          visited[String(current.id)] = true;
          chain.push(current);
          current = current.getParent();
        }
        var position = new Vec3(0);
        var scale = new Vec3(1);
        for (var i = chain.length - 1; i >= 0; --i) {
          position = position.add(chain[i].origin.multiply(scale));
          scale = scale.multiply(chain[i].scale);
        }
        var matrix = new Mat4();
        matrix.m[0] = scale.x;
        matrix.m[5] = scale.y;
        matrix.m[10] = scale.z;
        matrix.m[12] = position.x;
        matrix.m[13] = position.y;
        matrix.m[14] = position.z;
        return matrix;
      };
      let playing = seed.playing === true;
      layer.isPlaying = function(){ return playing; };
      layer.play = function(){ playing = true; globalThis.__hostActions.push({type:'playSound', name:layer.name}); };
      layer.pause = function(){ playing = false; globalThis.__hostActions.push({type:'pauseSound', name:layer.name}); };
      layer.stop = function(){ playing = false; globalThis.__hostActions.push({type:'stopSound', name:layer.name}); };
      layer.getAnimation = function(animation) {
        animation = animation == null ? '' : String(animation);
        return {
          play: function(){ globalThis.__hostActions.push({type:'playAnimation', name:layer.name, animation:animation}); },
          pause: function(){ globalThis.__hostActions.push({type:'pauseAnimation', name:layer.name, animation:animation}); },
          stop: function(){ globalThis.__hostActions.push({type:'pauseAnimation', name:layer.name, animation:animation}); }
        };
      };
      layer.getTextureAnimation = function() {
        return {
          play: function(){},
          pause: function(){},
          stop: function(){},
          setFrame: function(frame){ layer.__textureAnimationFrame = Number(frame || 0); }
        };
      };

      globalThis.__sceneLayersById[key] = layer;
      if (layer.name) globalThis.__sceneLayersByName[layer.name] = layer;
      return layer;
    };

    // A property factory seeds a shared layer through its tracked setter.
    // If module evaluation fails, that seed must not mask the authored
    // binding or replace another script's pending write to the same field.
    globalThis.__makePropertyFactory = function(property, register) {
      return function(id) {
        var seed = globalThis.__propertySeedLayer || {id:-id, name:''};
        var layer = globalThis.__sceneLayerForSeed(seed);
        var previous = layer.__values[property];
        var wasDirty = layer.__dirtyFields[property];
        try {
          register(id, property, seed, layer);
        } finally {
          if (!globalThis.__layers[id]) {
            layer.__values[property] = previous;
            if (!wasDirty) delete layer.__dirtyFields[property];
          }
        }
      };
    };

    globalThis.__configureSceneLayers = function(seeds) {
      seeds = seeds || [];
      globalThis.__sceneLayerOrder = [];
      var maxId = 999999;
      for (var i = 0; i < seeds.length; ++i) {
        var layer = globalThis.__sceneLayerForSeed(seeds[i]);
        globalThis.__sceneLayerOrder.push(layer);
        if (Number.isFinite(layer.id) && layer.id > maxId) {
          maxId = Math.floor(layer.id);
        }
      }
      if (globalThis.__nextCreatedLayerId <= maxId) {
        globalThis.__nextCreatedLayerId = maxId + 1;
      }
    };

    globalThis.__resolveSceneLayerRef = function(target) {
      if (target == null) return null;
      if (typeof target === 'string') {
        return globalThis.__sceneLayersByName[target] || null;
      }
      if (typeof target === 'number' && Number.isFinite(target)) {
        return globalThis.__sceneLayersById[String(target)] || null;
      }
      if (typeof target === 'object' && Number.isFinite(Number(target.id))) {
        return globalThis.__sceneLayersById[String(Number(target.id))] || target;
      }
      return null;
    };

    globalThis.IModelData = Object.freeze({POSITION:0, NORMAL:1, UV:2, COLOR:3});
    globalThis.__modelStreams = Object.create(null);
    globalThis.__effectWrites = [];
    globalThis.__passWrites = [];
    globalThis.__sceneHost = {
      getLayerByID: id => globalThis.__sceneLayersById[String(id)] || null,
      createModelData: function(config) {
        const shapes = config && config.shapes;
        if (!Array.isArray(shapes) || shapes.length !== 1) throw new TypeError("Expected a single mesh shape");
        const shape = shapes[0], format = shape.vertexFormat.join(',');
        if (format !== '0,1,2' && format !== '0,1,2,3') throw new TypeError('Unsupported mesh format');
        const model = {
          stride: format === '0,1,2' ? 8 : 12, material: String(shape.material),
          applyData(data) {
            const buffer = data.vertexBuffer;
            if (!(buffer instanceof Float32Array) || buffer.length % (3 * this.stride) || buffer.length > 4194304)
              throw new RangeError('Invalid dynamic triangle buffer');
            this.buffer = buffer.byteOffset === 0 ? buffer : new Float32Array(buffer);
            this.revision++;
          },
          revision: 0
        };
        model.applyData(shape);
        return model;
      },
      get time(){ return Number(globalThis.__sceneCtx.time || 0); },
      get currentTime(){ return Number(globalThis.__sceneCtx.time || 0); },
      get dt(){ return Number(globalThis.__sceneCtx.dt || 0); },
      get fps(){ return Number(globalThis.__sceneCtx.fps || 60); },
      getLayer: function(name){
        name = String(name);
        var existing = globalThis.__sceneLayersByName[name];
        if (existing) return existing;
        return globalThis.__sceneLayerForSeed({
          id: globalThis.__nextSyntheticLayerId--,
          name: name
        });
      },
      getLayerCount: function(){
        return globalThis.__sceneLayerOrder.length;
      },
      getLayerIndex: function(target){
        var layer = globalThis.__resolveSceneLayerRef(target);
        if (!layer) return -1;
        var order = globalThis.__sceneLayerOrder;
        for (var i = 0; i < order.length; ++i) {
          if (order[i] === layer || order[i].id === layer.id) return i;
        }
        return -1;
      },
      sortLayer: function(target, index){
        var layer = globalThis.__resolveSceneLayerRef(target);
        if (!layer || !Number.isFinite(layer.id) || layer.id < 0) return false;
        var order = globalThis.__sceneLayerOrder;
        for (var i = 0; i < order.length; ++i) {
          if (order[i] === layer || order[i].id === layer.id) {
            order.splice(i, 1);
            break;
          }
        }
        var rawIndex = Number(index);
        var dest = Number.isFinite(rawIndex) ? Math.floor(rawIndex) : order.length;
        if (dest < 0) dest = 0;
        if (dest > order.length) dest = order.length;
        order.splice(dest, 0, layer);
        globalThis.__sceneStructuralEvents.push({
          type: 'sortLayer',
          id: layer.id,
          index: dest
        });
        return true;
      },
      createLayer: function(config){
        var isObject = config != null && typeof config === 'object';
        var asset = typeof config === 'string'
          ? config
          : String((isObject && (config.image || config.model || config.file || config.asset)) || '');
        var id = globalThis.__nextCreatedLayerId++;
        if (isObject && config.model && config.model.buffer instanceof Float32Array) {
          globalThis.__modelStreams[id] = config.model;
          asset = config.model.material;
        }
        var canvas = globalThis.__hostVec3(globalThis.__sceneCtx.canvasSize);
        var creator = globalThis.__currentScriptLayer;
        var seed = {
          id: id,
          name: isObject && config.name != null ? String(config.name) : '',
          origin: isObject && config.origin != null
            ? config.origin
            : {x: canvas.x * 0.5, y: canvas.y * 0.5, z: 0},
          scale: isObject && config.scale != null ? config.scale : {x: 1, y: 1, z: 1},
          angles: isObject && config.angles != null ? config.angles : {x: 0, y: 0, z: 0},
          size: isObject && config.size != null
            ? config.size
            : (creator ? creator.size : {x: 0, y: 0, z: 0}),
          visible: isObject && config.visible != null ? Boolean(config.visible) : true,
          alpha: isObject && config.alpha != null ? Number(config.alpha) : 1,
          color: isObject && config.color != null ? config.color : {x: 1, y: 1, z: 1},
          alignment: isObject && config.alignment != null ? String(config.alignment) : '',
          parallaxDepth: isObject && config.parallaxDepth != null
            ? config.parallaxDepth
            : {x: 0, y: 0}
        };
        var layer = globalThis.__sceneLayerForSeed(seed);
        globalThis.__sceneLayerOrder.push(layer);
        globalThis.__sceneStructuralEvents.push({
          type: 'createLayer',
          id: id,
          asset: asset,
          meshStride: globalThis.__modelStreams[id]?.stride || 0,
          text: isObject && typeof config.text === 'string' ? config.text : null,
          pointSize: isObject && Number(config.pointsize),
          font: isObject && String(config.font || ''),
          name: layer.name,
          workshopId: String(globalThis.__currentScriptWorkshopId || ''),
          creatorId: creator && Number.isFinite(creator.id) ? creator.id : -1,
          origin: [layer.origin.x, layer.origin.y, layer.origin.z],
          scale: [layer.scale.x, layer.scale.y, layer.scale.z],
          angles: [layer.angles.x, layer.angles.y, layer.angles.z],
          alpha: layer.alpha,
          color: [layer.color.x, layer.color.y, layer.color.z],
          visible: layer.visible,
          alignment: layer.alignment,
          parallaxDepth: [layer.parallaxDepth.x, layer.parallaxDepth.y]
        });
        return layer;
      },
      destroyLayer: function(target){
        var layer = globalThis.__resolveSceneLayerRef(target);
        if (!layer || !Number.isFinite(layer.id) || layer.id < 0) return false;
        var order = globalThis.__sceneLayerOrder;
        for (var i = 0; i < order.length; ++i) {
          if (order[i] === layer || order[i].id === layer.id) {
            order.splice(i, 1);
            break;
          }
        }
        delete globalThis.__modelStreams[layer.id];
        delete globalThis.__sceneLayersById[String(layer.id)];
        if (layer.name && globalThis.__sceneLayersByName[layer.name] === layer) {
          delete globalThis.__sceneLayersByName[layer.name];
        }
        globalThis.__sceneStructuralEvents.push({
          type: 'destroyLayer',
          id: layer.id
        });
        return true;
      }
    };

    globalThis.__sceneInput = {
      get cursorWorldPosition(){ return globalThis.__hostVec3(globalThis.__sceneCtx.cursorWorldPosition); },
      get cursorScreenPosition(){ return globalThis.__hostVec3(globalThis.__sceneCtx.cursorScreenPosition); },
      get cursorLeftDown(){ return Boolean(globalThis.__sceneCtx.cursorLeftDown); }
    };

    globalThis.__sceneLocalStorage = {
      get: function(key){ return globalThis.__localStorageData[String(key)]; },
      set: function(key, value){ globalThis.__localStorageData[String(key)] = value; globalThis.__localStorageDirty = true; },
      delete: function(key){ delete globalThis.__localStorageData[String(key)]; globalThis.__localStorageDirty = true; },
      clear: function(){ globalThis.__localStorageData = {}; globalThis.__localStorageDirty = true; }
    };

    globalThis.__createTimerHost = function() {
      var records = {};
      var nextId = 1;
      function schedule(callback, milliseconds, repeats) {
        var id = nextId++;
        var delay = Math.max(0, Number(milliseconds || 0) / 1000);
        var now = Number(globalThis.__sceneCtx.time || 0);
        records[id] = {callback:callback, delay:delay, due:now + delay, repeats:repeats};
        var cancel = function(){ delete records[id]; };
        cancel.__timerId = id;
        return cancel;
      }
      return {
        setTimeout: function(callback, milliseconds){ return schedule(callback, milliseconds, false); },
        setInterval: function(callback, milliseconds){ return schedule(callback, milliseconds, true); },
        clear: function(token){
          if (typeof token === 'function') token();
          else if (token && token.__timerId) delete records[token.__timerId];
          else delete records[Number(token)];
        },
        run: function(){
          var now = Number(globalThis.__sceneCtx.time || 0);
          Object.keys(records).forEach(function(key){
            var record = records[key];
            if (!record || record.due > now) return;
            if (record.repeats) record.due = now + record.delay;
            else delete records[key];
            record.callback();
          });
        }
      };
    };

    // Per-context storage, never shared between a pending and a visible scene.
    // Arrays here represent RGB; a script receives a new Vec3 on every read.
    (function() {
      let values = {}, changed = {};
      const consumers = new WeakSet();
      function copy(source) {
        const result = {};
        for (const key of Object.keys(source)) {
          const v = source[key];
          result[key] = Array.isArray(v) ? globalThis.__hostVec3(v) : v;
        }
        return result;
      }
      globalThis.__setProjectControls = function(next) {
        changed = {};
        for (const key of Object.keys(next)) {
          const v = next[key], old = values[key];
          if (Array.isArray(v) && Array.isArray(old) && v.every((x, i) => x === old[i])) continue;
          if (v !== old) changed[key] = v;
        }
        values = next;
      };
      globalThis.__projectControls = function(engine) {
        consumers.add(engine);
        return copy(values);
      };
      globalThis.__propertyEvent = function(engine, local, initial) {
        // Preserve existing bindings for controllers that do not read this API.
        if (!consumers.has(engine)) return local;
        const result = copy(initial ? values : changed);
        for (const key of Object.keys(local)) {
          if (!Object.prototype.hasOwnProperty.call(values, key) && key !== '__proto__') result[key] = local[key];
        }
        return result;
      };
    })();

    globalThis.__makeSceneEngine = function(timerHost) {
      return {
        AUDIO_RESOLUTION_16: 16,
        AUDIO_RESOLUTION_32: 32,
        AUDIO_RESOLUTION_64: 64,
        registerAsset: function(path) { return String(path); },
        get screenResolution(){ return globalThis.__hostVec3(globalThis.__sceneCtx.canvasSize); },
        get userProperties(){ return globalThis.__projectControls(this); },
        get frametime(){ return Number(globalThis.__sceneCtx.dt || 0); },
        get runtime(){ return Number(globalThis.__sceneCtx.time || 0); },
        get time(){ return Number(globalThis.__sceneCtx.time || 0); },
        get canvasSize(){ return globalThis.__hostVec3(globalThis.__sceneCtx.canvasSize); },
        registerAudioBuffers: function(resolution){ return globalThis.__registerAudioBuffers(resolution); },
        setTimeout: function(callback, milliseconds){ return timerHost.setTimeout(callback, milliseconds); },
        setInterval: function(callback, milliseconds){ return timerHost.setInterval(callback, milliseconds); },
        clearTimeout: function(token){ timerHost.clear(token); },
        clearInterval: function(token){ timerHost.clear(token); },
        openUserShortcut: function(name){ globalThis.__hostActions.push({type:'openUserShortcut', name:String(name)}); },
        isPortrait: function(){ var s=this.canvasSize; return s.y > s.x; },
        isLandscape: function(){ var s=this.canvasSize; return s.x >= s.y; },
        isWallpaper: function(){ return true; },
        isScreensaver: function(){ return false; },
        isMobileDevice: function(){ return false; },
        isDesktopDevice: function(){ return true; },
        isRunningInEditor: function(){ return false; }
      };
    };

    globalThis.__normalizeSceneEvent = function(event) {
      event = event || {};
      ['worldPosition', 'screenPosition', 'textColor', 'primaryColor', 'secondaryColor', 'backgroundColor'].forEach(function(key){
        if (event[key] != null) event[key] = globalThis.__hostVec3(event[key]);
      });
      return event;
    };
    """#

    private static let eventNames = [
        "cursorClick", "cursorDown", "cursorUp", "cursorMove",
        "cursorEnter", "cursorLeave", "mediaPlaybackChanged",
        "mediaTimelineChanged", "mediaThumbnailChanged",
        "mediaPropertiesChanged",
    ]

    private static func normalizedBody(_ source: String) -> String {
        var body = source
        body = body.replacingOccurrences(of: "'use strict';", with: "")
        body = body.replacingOccurrences(of: "\"use strict\";", with: "")
        body = body.replacingOccurrences(of: "export ", with: "")
        return stripImportLines(body)
    }

    static func transform(source: String, layerId: Int) -> String {
        let body = normalizedBody(source)
        let eventMap = eventRegistrationSource()
        return """
        (function() {
          var __id = \(layerId);
          var __props = Object.assign({}, globalThis.__layerSeedProps || {});
          var __seedLayer = globalThis.__propertySeedLayer || {id:-__id, name:''};
          var thisLayer = globalThis.__sceneLayerForSeed(__seedLayer);
          thisLayer.text = String(globalThis.__layerSeedText || '');
          var thisScene = globalThis.__sceneHost;
          var input = globalThis.__sceneInput;
          var localStorage = globalThis.__sceneLocalStorage;
          var __timerHost = globalThis.__createTimerHost();
          var engine = globalThis.__makeSceneEngine(__timerHost);
          var setTimeout = engine.setTimeout.bind(engine);
          var setInterval = engine.setInterval.bind(engine);
          var clearTimeout = engine.clearTimeout.bind(engine);
          var clearInterval = engine.clearInterval.bind(engine);
          function createScriptProperties() {
            var builder = {
              addSlider:   function(o){ if (!(o.name in __props)) __props[o.name] = o.value; return builder; },
              addCheckbox: function(o){ if (!(o.name in __props)) __props[o.name] = o.value; return builder; },
              addCombo:    function(o){ if (!(o.name in __props)) __props[o.name] = o.value; return builder; },
              addColor:    function(o){ if (!(o.name in __props)) __props[o.name] = o.value; return builder; },
              addText:     function(o){ if (!(o.name in __props)) __props[o.name] = o.value; return builder; },
              finish:      function(){ return __props; }
            };
            return builder;
          }
        \(body)
          var __scriptWorkshopId = (typeof __workshopId !== 'undefined') ? String(__workshopId) : '';
          function __withScriptScope(fn) {
            var prevW = globalThis.__currentScriptWorkshopId;
            var prevL = globalThis.__currentScriptLayer;
            globalThis.__currentScriptWorkshopId = __scriptWorkshopId;
            globalThis.__currentScriptLayer = thisLayer;
            try { return fn(); }
            finally {
              globalThis.__currentScriptWorkshopId = prevW;
              globalThis.__currentScriptLayer = prevL;
            }
          }
          var __initialized = false;
          var __events = \(eventMap);
          globalThis.__layers[__id] = {
            thisLayer: thisLayer,
            thisScene: thisScene,
            _init: function() {
              __withScriptScope(function() {
                if (typeof init === 'function') init();
                __initialized = true;
                if (typeof applyUserProperties === 'function') applyUserProperties(globalThis.__propertyEvent(engine, __props, true));
              });
            },
            _destroy: (typeof destroy === 'function') ? destroy : null,
            _tick: function() {
              __withScriptScope(function() {
                __timerHost.run();
                if (typeof update === 'function') {
                  var result = update(thisLayer.text);
                  if (typeof result === 'string') thisLayer.text = result;
                }
              });
            },
            _event: function(name, event) {
              __withScriptScope(function() {
                var callback = __events[name];
                if (callback) callback(globalThis.__normalizeSceneEvent(event));
              });
            },
            _eventNames: Object.keys(__events).reduce(function(result, name){ result[name] = typeof __events[name] === 'function'; return result; }, {}),
            _setProperties: function(changed) {
              Object.keys(changed || {}).forEach(function(key){ __props[key] = changed[key]; });
              if (__initialized && typeof applyUserProperties === 'function') applyUserProperties(globalThis.__propertyEvent(engine, changed || {}, false));
            },
            _scriptProperties: (typeof scriptProperties !== 'undefined') ? scriptProperties : __props
          };
        })();
        """
    }

    static func transformProperty(
        source: String,
        layerId: Int,
        property: WESceneScriptedProperty
    ) -> String {
        """
        (\(transformPropertyFactory(
            source: source,
            property: property
        )))(\(layerId));
        """
    }

    /// Builds one reusable factory per exact source/property pair. Calling the
    /// factory still executes the complete module body in a fresh lexical
    /// environment, so top-level state remains isolated between layers while
    /// JavaScriptCore can share the nested function code.
    static func transformPropertyFactory(
        source: String,
        property: WESceneScriptedProperty
    ) -> String {
        let body = normalizedBody(source)
        let kind: String
        switch property {
        case .origin, .scale, .angles, .color: kind = "vec3"
        case .visible: kind = "bool"
        case .alpha: kind = "number"
        }
        let eventMap = eventRegistrationSource()

        return """
        globalThis.__makePropertyFactory('\(property.rawValue)', function(__id, __property, __seedLayer, thisLayer) {
          var __kind = '\(kind)';
          var __props = Object.assign({}, globalThis.__layerSeedProps || {});
          var __value = globalThis.__coerceSceneValue(globalThis.__propertySeedValue, __kind);
          thisLayer[__property] = __value;
          var thisScene = globalThis.__sceneHost;
          var input = globalThis.__sceneInput;
          var localStorage = globalThis.__sceneLocalStorage;
          var __timerHost = globalThis.__createTimerHost();
          var engine = globalThis.__makeSceneEngine(__timerHost);
          var setTimeout = engine.setTimeout.bind(engine);
          var setInterval = engine.setInterval.bind(engine);
          var clearTimeout = engine.clearTimeout.bind(engine);
          var clearInterval = engine.clearInterval.bind(engine);
          function __makeObjectProxy(name, property) {
            var object = {
              play: function(){ globalThis.__hostActions.push({type:'playSound', name:name}); },
              pause: function(){ globalThis.__hostActions.push({type:'pauseSound', name:name}); },
              getAnimation: function(animation) {
                animation = animation == null ? '' : String(animation);
                return {
                  play: function(){ globalThis.__hostActions.push({type:'playAnimation', name:name, animation:animation, property:property}); },
                  pause: function(){ globalThis.__hostActions.push({type:'pauseAnimation', name:name, animation:animation, property:property}); },
                  stop: function(){ globalThis.__hostActions.push({type:'pauseAnimation', name:name, animation:animation, property:property}); }
                };
              }
            };
            Object.defineProperty(object, property, {
              get: function(){ return __value; },
              set: function(value){ __accept(value); }
            });
            return object;
          }
          var thisObject = __makeObjectProxy(String(__seedLayer.name || ''), __property);
          function createScriptProperties() {
            var builder = {
              addSlider:   function(o){ if (!(o.name in __props)) __props[o.name] = o.value; return builder; },
              addCheckbox: function(o){ if (!(o.name in __props)) __props[o.name] = o.value; return builder; },
              addCombo:    function(o){ if (!(o.name in __props)) __props[o.name] = o.value; return builder; },
              addColor:    function(o){ if (!(o.name in __props)) __props[o.name] = o.value; return builder; },
              addText:     function(o){ if (!(o.name in __props)) __props[o.name] = o.value; return builder; },
              finish:      function(){ return __props; }
            };
            return builder;
          }
        \(body)
          function __accept(result) {
            if (typeof result !== 'undefined') __value = globalThis.__coerceSceneValue(result, __kind);
            thisLayer[__property] = __value;
          }
          var __scriptWorkshopId = (typeof __workshopId !== 'undefined') ? String(__workshopId) : '';
          function __withScriptScope(fn) {
            var prevW = globalThis.__currentScriptWorkshopId;
            var prevL = globalThis.__currentScriptLayer;
            globalThis.__currentScriptWorkshopId = __scriptWorkshopId;
            globalThis.__currentScriptLayer = thisLayer;
            try { return fn(); }
            finally {
              globalThis.__currentScriptWorkshopId = prevW;
              globalThis.__currentScriptLayer = prevL;
            }
          }
          var __initialized = false;
          var __events = \(eventMap);
          globalThis.__layers[__id] = {
            thisLayer: thisLayer,
            thisScene: thisScene,
            _init: function() {
              __withScriptScope(function() {
                if (typeof init === 'function') __accept(init(__value));
                __initialized = true;
                if (typeof applyUserProperties === 'function') applyUserProperties(globalThis.__propertyEvent(engine, __props, true));
              });
            },
            _destroy: (typeof destroy === 'function') ? destroy : null,
            _tick: function() {
              __withScriptScope(function() {
                __timerHost.run();
                if (thisLayer[__property] !== __value) __value = globalThis.__coerceSceneValue(thisLayer[__property], __kind);
                if (typeof update === 'function') __accept(update(__value));
              });
            },
            _event: function(name, event) {
              __withScriptScope(function() {
                var callback = __events[name];
                if (callback) callback(globalThis.__normalizeSceneEvent(event));
                if (thisLayer[__property] !== __value) __value = globalThis.__coerceSceneValue(thisLayer[__property], __kind);
              });
            },
            _eventNames: Object.keys(__events).reduce(function(result, name){ result[name] = typeof __events[name] === 'function'; return result; }, {}),
            _setBoundVisibility: function(value) {
              // Seed init(value) as well as the shared layer. A cold launch
              // must not overwrite a restored setting with the editor default.
              if (__property === 'visible') __accept(value);
            },
            _setProperties: function(changed) {
              Object.keys(changed || {}).forEach(function(key){ __props[key] = changed[key]; });
              if (__initialized && typeof applyUserProperties === 'function') applyUserProperties(globalThis.__propertyEvent(engine, changed || {}, false));
            },
            _value: function(){ return __value; },
            _scriptProperties: (typeof scriptProperties !== 'undefined') ? scriptProperties : __props
          };
        })
        """
    }

    static func transformValue(
        source: String,
        layerId: Int,
        kind: SceneScriptValueKind
    ) -> String {
        let body = normalizedBody(source)
        let eventMap = eventRegistrationSource()
        return """
        (function() {
          var __id = \(layerId);
          var __kind = '\(kind.rawValue)';
          var __property = String(globalThis.__settingPropertyName || 'value');
          var __props = Object.assign({}, globalThis.__layerSeedProps || {});
          var __seedLayer = globalThis.__propertySeedLayer || {id:-__id, name:''};
          var thisLayer = globalThis.__sceneLayerForSeed(__seedLayer);
          var __value = globalThis.__coerceSceneValue(
            globalThis.__propertySeedValue,
            __kind
          );
          var thisScene = globalThis.__sceneHost;
          var input = globalThis.__sceneInput;
          var localStorage = globalThis.__sceneLocalStorage;
          var __timerHost = globalThis.__createTimerHost();
          var engine = globalThis.__makeSceneEngine(__timerHost);
          var setTimeout = engine.setTimeout.bind(engine);
          var setInterval = engine.setInterval.bind(engine);
          var clearTimeout = engine.clearTimeout.bind(engine);
          var clearInterval = engine.clearInterval.bind(engine);
          function __accept(result) {
            if (typeof result !== 'undefined') {
              __value = globalThis.__coerceSceneValue(result, __kind);
            }
          }
          var thisObject = {
            play: function(){ globalThis.__hostActions.push({type:'playSound', name:String(__seedLayer.name || '')}); },
            pause: function(){ globalThis.__hostActions.push({type:'pauseSound', name:String(__seedLayer.name || '')}); },
            getAnimation: function(animation) {
              animation = animation == null ? '' : String(animation);
              return {
                play: function(){ globalThis.__hostActions.push({type:'playAnimation', name:String(__seedLayer.name || ''), animation:animation}); },
                pause: function(){ globalThis.__hostActions.push({type:'pauseAnimation', name:String(__seedLayer.name || ''), animation:animation}); },
                stop: function(){ globalThis.__hostActions.push({type:'pauseAnimation', name:String(__seedLayer.name || ''), animation:animation}); }
              };
            }
          };
          Object.defineProperty(thisObject, __property, {
            enumerable: true,
            get: function(){ return __value; },
            set: function(value){ __accept(value); }
          });
          function createScriptProperties() {
            var builder = {
              addSlider:   function(o){ if (!(o.name in __props)) __props[o.name] = o.value; return builder; },
              addCheckbox: function(o){ if (!(o.name in __props)) __props[o.name] = o.value; return builder; },
              addCombo:    function(o){ if (!(o.name in __props)) __props[o.name] = o.value; return builder; },
              addColor:    function(o){ if (!(o.name in __props)) __props[o.name] = o.value; return builder; },
              addText:     function(o){ if (!(o.name in __props)) __props[o.name] = o.value; return builder; },
              finish:      function(){ return __props; }
            };
            return builder;
          }
        \(body)
          var __scriptWorkshopId = (typeof __workshopId !== 'undefined') ? String(__workshopId) : '';
          function __withScriptScope(fn) {
            var prevW = globalThis.__currentScriptWorkshopId;
            var prevL = globalThis.__currentScriptLayer;
            globalThis.__currentScriptWorkshopId = __scriptWorkshopId;
            globalThis.__currentScriptLayer = thisLayer;
            try { return fn(); }
            finally {
              globalThis.__currentScriptWorkshopId = prevW;
              globalThis.__currentScriptLayer = prevL;
            }
          }
          var __initialized = false;
          var __events = \(eventMap);
          globalThis.__layers[__id] = {
            thisLayer: thisLayer,
            thisScene: thisScene,
            _init: function() {
              __withScriptScope(function() {
                if (typeof init === 'function') __accept(init(__value));
                __initialized = true;
                if (typeof applyUserProperties === 'function') applyUserProperties(globalThis.__propertyEvent(engine, __props, true));
              });
            },
            _destroy: (typeof destroy === 'function') ? destroy : null,
            _tick: function() {
              __withScriptScope(function() {
                __timerHost.run();
                if (typeof update === 'function') __accept(update(__value));
              });
            },
            _event: function(name, event) {
              __withScriptScope(function() {
                var callback = __events[name];
                if (callback) callback(globalThis.__normalizeSceneEvent(event));
              });
            },
            _eventNames: Object.keys(__events).reduce(function(result, name){ result[name] = typeof __events[name] === 'function'; return result; }, {}),
            _setProperties: function(changed) {
              Object.keys(changed || {}).forEach(function(key){ __props[key] = changed[key]; });
              if (__initialized && typeof applyUserProperties === 'function') applyUserProperties(globalThis.__propertyEvent(engine, changed || {}, false));
            },
            _value: function(){ return __value; },
            _scriptProperties: (typeof scriptProperties !== 'undefined') ? scriptProperties : __props
          };
        })();
        """
    }

    private static func eventRegistrationSource() -> String {
        let entries = eventNames.map { name in
            "'\(name)': (typeof \(name) === 'function') ? \(name) : null"
        }
        return "{" + entries.joined(separator: ",") + "}"
    }

    /// Removes whole-line ES6 `import` statements. The official runtime loads
    /// these modules globally; our stdlib injects the same symbols up front.
    static func stripImportLines(_ source: String) -> String {
        source.components(separatedBy: "\n").filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return !trimmed.hasPrefix("import ") && trimmed != "import"
        }.joined(separator: "\n")
    }
}
