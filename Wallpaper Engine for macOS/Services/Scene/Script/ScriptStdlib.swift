import Foundation

/// Public value types for scene scripts. One bootstrap per JavaScriptCore global.
/// Implementation uses an axis list shared by each vector width. Instances
/// expose only component fields so the host can still enumerate plain values.
enum ScriptStdlib {
    static let bootstrap = #"""
    ((root) => {
      const axes = ['x', 'y', 'z', 'w'];
      const component = (value, key) => typeof value === 'number' ? value : value[key];
      const interpolate = (from, to, weight) => from + weight * (to - from);
      class Coordinates {
        constructor(width, args) {
          const seed = args[0];
          const parsed = typeof seed === 'string' ? seed.trim().split(/\s+/).map(Number.parseFloat) : null;
          const other = seed instanceof Coordinates;
          let fill = seed === undefined ? 0 : seed;
          for (let index = 0; index < width; index++) {
            const key = axes[index];
            if (parsed) this[key] = parsed[index];
            else if (other) this[key] = seed[key] ?? 0;
            else {
              if (index === 2 && typeof args[1] === 'number') fill = 0;
              if (index === 3 && typeof args[2] === 'number') fill = args[2];
              this[key] = typeof args[index] === 'number' ? args[index] : fill;
            }
          }
        }
        map(fn) {
          const dest = new this.constructor();
          for (const key of this.constructor.keys) dest[key] = fn(this[key], key);
          return dest;
        }
        zip(value, operation) {
          return this.map((a, k) => {
            const b = component(value, k);
            return b === undefined ? a : operation(a, b, k);
          });
        }
        copy() { return new this.constructor(this); }
        add(rhs) { return this.zip(rhs, (a,b) => a+b); }
        subtract(rhs) { return this.zip(rhs, (a,b) => a-b); }
        multiply(rhs) { return this.zip(rhs, (a,b) => a*b); }
        divide(rhs) { return this.zip(rhs, (a,b) => a/b); }
        min(rhs) { return this.zip(rhs, (a,b) => Math.min(a,b)); }
        max(rhs) { return this.zip(rhs, (a,b) => Math.max(a,b)); }
        mix(rhs, amount) { return this.zip(rhs, (a,b,k) => interpolate(a,b,component(amount,k))); }
        dot(rhs) { return this.constructor.keys.reduce((sum,k) => sum + this[k] * rhs[k], 0); }
        lengthSqr() { return this.dot(this); }
        length() { return Math.sqrt(this.lengthSqr()); }
        normalize() { const norm = this.length(); return this.map(x => x / norm); }
        reflect(normal) {
          const projection = this.dot(normal);
          return this.zip(normal, (v, n) => v - (projection + projection) * n);
        }
        equals(rhs) {
          return rhs instanceof this.constructor &&
            this.constructor.keys.every(k => Math.abs(rhs[k] - this[k]) < 1e-5);
        }
        toString() { return this.constructor.keys.map(k => this[k]).join(' '); }
        toJSONString() { return String(this); }
      }
      for (const op of ['abs','floor','ceil','round','sign']) {
        Object.defineProperty(Coordinates.prototype, op, {
          value() { return this.map(v => Math[op](v)); }, writable: true, configurable: true
        });
      }
      class Vec2 extends Coordinates {
        constructor(...values) { super(2, values); }
        perpendicular() { return new Vec2(-this.y, this.x); }
      }
      class Vec3 extends Coordinates {
        constructor(...values) { super(3, values); }
        cross(rhs) {
          const det = (i, j) => this[i] * rhs[j] - this[j] * rhs[i];
          return new Vec3(det('y','z'), det('z','x'), det('x','y'));
        }
      }
      class Vec4 extends Coordinates { constructor(...values) { super(4, values); } }
      [Vec2, Vec3, Vec4].forEach((type,i) => {
        Object.defineProperty(type, 'keys', {value: Object.freeze(axes.slice(0, 2 + i))});
      });

      class Transform {
        constructor(n) {
          this.m = Array.from({length: n*n}, (_, i) => +(i % (n+1) === 0));
        }
        translation(input) {
          const size = Math.sqrt(this.m.length);
          const offset = this.m.length - size;
          const Type = size === 3 ? Vec2 : Vec3;
          if (input instanceof Type || input instanceof Vec2) {
            Type.keys.forEach((key,i) => { this.m[offset+i] = input[key] ?? 0; });
            return this;
          }
          return new Type(...this.m.slice(offset, -1));
        }
        toString() { return this.m.join(' '); }
        toJSONString() { return this.toString(); }
      }
      const radians = Math.PI / 180;
      class Mat3 extends Transform {
        constructor() { super(3); }
        angle() { const [a,b] = this.m; return Math.atan2(a,-b) / radians; }
      }
      class Mat4 extends Transform {
        constructor() { super(4); }
        column(i) { return new Vec3(...this.m.slice(i*4,i*4+3)); }
        right() { return this.column(0); }
        up() { return this.column(1); }
        forward() { return this.column(2); }
        transformDirection({x,y,z}) {
          const m = this.m;
          return new Vec3(m[0]*x + m[4]*y + m[8]*z,
                          m[1]*x + m[5]*y + m[9]*z,
                          m[2]*x + m[6]*y + m[10]*z);
        }
        transformPoint(v) { return this.transformDirection(v).add(this.translation()); }
      }
      const WEMath = {
        deg2rad: radians, rad2deg: 1/radians, mix: interpolate,
        smoothStep(lo, hi, v) {
          const u = (v-lo)/(hi-lo);
          return u <= 0 ? 0 : u >= 1 ? 1 : (3-u-u)*u*u;
        }
      };
      const WEVector = {
        angleVector2(degrees) {
          const phase = radians * degrees;
          return new Vec2(Math.cos(phase), Math.sin(phase));
        },
        vectorAngle2({x,y}) { return Math.atan2(y,x) / radians; }
      };
      const WEColor = {
        normalizeColor: c => new Vec3(c.x,c.y,c.z).divide(255),
        expandColor: c => new Vec3(c.x,c.y,c.z).multiply(255),
        rgb2hsv({x,y,z}) {
          const channels = [x,y,z];
          const peak = Math.max(...channels);
          const range = peak - Math.min(...channels);
          if (!range) return new Vec3(0,0,peak);
          const i = channels.indexOf(peak);
          const delta = channels[(i+1)%3] - channels[(i+2)%3];
          return new Vec3(((2*i + delta/range + 6)%6)/6, peak ? range/peak : 0, peak);
        },
        hsv2rgb({x,y,z}) {
          const phase = (x - Math.floor(x))*6;
          const sample = shift => {
            const ramp = Math.abs((phase + shift)%6 - 3) - 1;
            return z * (1 - y * (1 - Math.min(1, Math.max(0, ramp))));
          };
          return new Vec3(sample(0), sample(4), sample(2));
        }
      };
      class MediaPlaybackEvent {}
      ['STOPPED', 'PLAYING', 'PAUSED'].forEach((name, i) => {
        MediaPlaybackEvent['PLAYBACK_' + name] = i;
      });
      const bank = Object.create(null);
      function register(size) {
        const n = Number(size);
        if (![16,32,64].includes(n)) throw new RangeError('Expected 16, 32 or 64 frequency bands');
        const bank = root.__audioBuffersByResolution;
        if (!bank[n]) {
          bank[n] = {};
          for (const key of ['left','right','average']) bank[n][key] = new Float32Array(n);
        }
        return bank[n];
      }
      function publish(size, first, second) {
        const dest = root.__registerAudioBuffers(size);
        const at = (values, i) => {
          const value = Number(values?.[i]);
          return Number.isFinite(value) ? value : 0;
        };
        for (let i=0; i<dest.average.length; i++) {
          const a = at(first, i), b = at(second || first, i);
          dest.left[i] = a;
          dest.right[i] = b;
          dest.average[i] = (a+b)/2;
        }
      }
      Object.assign(root, {Vec2,Vec3,Vec4,Mat3,Mat4,WEMath,WEVector,WEColor,MediaPlaybackEvent,
        shared: root.shared || {}, __audioBuffersByResolution: bank,
        __registerAudioBuffers: register, __setAudioBuffers: publish});
    })(globalThis);
    """#
}
