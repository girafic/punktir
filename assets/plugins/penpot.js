// The object `penpot` as a plugin sees it. The names follow
// `plugin-types/index.d.ts` from Penpot 2.20, the app does the work: every
// access is a call of `host`, the answer comes at once.
//
// The expression yields a function. It gets the access to the app and returns
// the function that accepts messages from there.
(function (host, encodeBytes, decodeBytes) {
  'use strict';

  const REF = Symbol('ref');
  const STATE = Symbol('state');
  const stringify = JSON.stringify;
  const parse = JSON.parse;

  // --- Values there and back ----------------------------------------------

  const isObject = (value) => value !== null && typeof value === 'object';

  const viewKinds = {
    Int8Array, Uint8Array, Uint8ClampedArray, Int16Array, Uint16Array,
    Int32Array, Uint32Array, Float32Array, Float64Array, BigInt64Array,
    BigUint64Array, DataView,
  };

  function bytesOf(value) {
    if (value instanceof ArrayBuffer) return new Uint8Array(value);
    return new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
  }

  // Values for the app. What JSON does not know gets a short form with a dollar
  // sign.
  function pack(value, depth = 0) {
    switch (typeof value) {
      case 'undefined':
        return { $u: 1 };
      case 'number':
        return Number.isFinite(value) ? value : { $n: String(value) };
      case 'bigint':
        return { $i: String(value) };
      case 'function':
        return { $f: 1 };
      case 'symbol':
        return { $s: 1 };
      case 'string':
      case 'boolean':
        return value;
    }
    if (value === null) return null;
    const ref = value[REF];
    if (ref) return { $: ref };
    if (value instanceof Date) return { $d: value.getTime() };
    if (value instanceof ArrayBuffer || ArrayBuffer.isView(value)) {
      return { $b: encodeBytes(bytesOf(value)) };
    }
    if (depth > 40) throw new Error('[PENPOT PLUGIN] Value is too deeply nested');
    if (Array.isArray(value)) return value.map((item) => pack(item, depth + 1));
    const result = {};
    for (const key in value) {
      const item = value[key];
      if (item !== undefined && typeof item !== 'function') {
        result[key] = pack(item, depth + 1);
      }
    }
    return result;
  }

  function unpack(value) {
    if (!isObject(value)) return value;
    if (Array.isArray(value)) return value.map(unpack);
    if ('$' in value) return proxyOf(value.$);
    if ('$u' in value) return undefined;
    if ('$n' in value) return Number(value.$n);
    if ('$d' in value) return new Date(value.$d);
    if ('$b' in value) return decodeBytes(value.$b);
    if ('$p' in value) {
      return new Promise((resolve, reject) => {
        pending.set(value.$p, { resolve, reject });
      });
    }
    const result = {};
    for (const key of Object.keys(value)) result[key] = unpack(value[key]);
    return result;
  }

  // --- Calls --------------------------------------------------------------

  const pending = new Map();
  const flags = { naturalChildOrdering: false, throwValidationErrors: false };

  function print(level, values) {
    host('log', stringify([level, values.map(describe).join(' ')]));
  }

  function describe(value) {
    if (typeof value === 'string') return value;
    if (value instanceof Error) {
      return value.stack ? `${value}\n${value.stack}` : `${value}`;
    }
    if (!isObject(value)) return String(value);
    if (value[REF]) return `[${value[REF].k} ${value[REF].i ?? ''}]`;
    const seen = [];
    try {
      return stringify(value, (_, item) => {
        if (typeof item === 'bigint') return `${item}n`;
        if (!isObject(item)) return item;
        if (seen.includes(item)) return '…';
        seen.push(item);
        return item;
      });
    } catch {
      return Object.prototype.toString.call(value);
    }
  }

  function failure(answer) {
    if (answer.code === undefined) return new Error(answer.e);
    const value = answer.e === undefined ? '' : `: ${answer.e}`;
    return new Error(`[PENPOT PLUGIN] Value not valid${value}. Code: :${answer.code}`);
  }

  // Penpot only throws for invalid values if the plugin wants it.
  function ask(name, ...args) {
    const answer = parse(host(name, stringify(args)));
    if (answer === null) return undefined;
    if ('e' in answer || 'code' in answer) {
      const error = failure(answer);
      if (answer.code === undefined || flags.throwValidationErrors) throw error;
      print('error', [error.message]);
      return 'v' in answer ? unpack(answer.v) : null;
    }
    return answer.v;
  }

  const read = (ref, name) => ask('get', ref, name);
  const write = (ref, name, value) => ask('set', ref, name, pack(value));
  const invoke = (ref, name, args) => unpack(ask('call', ref, name, args.map((a) => pack(a))));

  // --- Live values --------------------------------------------------------

  // Fills, strokes and the like are plain objects that pass their changes on to
  // the layer at once.
  function live(data, fields, commit) {
    const state = { ...data };
    const result = {};
    Object.defineProperty(result, STATE, { value: state });
    for (const [name, field] of Object.entries(fields)) {
      const { get, set, fixed } = field === 1 ? {} : field;
      Object.defineProperty(result, name, {
        enumerable: true,
        configurable: true,
        get: () => (get ? get(state, commit) : state[name]),
        set: fixed
          ? undefined
          : (value) => {
              if (set) {
                set(state, value);
              } else {
                state[name] = value;
              }
              commit(name);
            },
      });
    }
    return result;
  }

  function liveArray(items, make, commit) {
    let result = [];
    const save = () => commit(result);
    result = items.map((item) => make(item, save));
    return result;
  }

  const plain = (value) => unpack(pack(value));

  const stopFields = { color: 1, opacity: 1, offset: 1 };

  const gradientFields = {
    type: 1,
    startX: 1,
    startY: 1,
    endX: 1,
    endY: 1,
    width: 1,
    stops: {
      get: (state, commit) =>
        liveArray(
          state.stops ?? [],
          (stop, save) => live(stop, stopFields, save),
          (stops) => {
            state.stops = plain(stops);
            commit('stops');
          },
        ),
      set: (state, value) => {
        state.stops = plain(value);
      },
    },
  };

  // Color, gradient and image exclude each other.
  function paintFields(prefix) {
    const color = `${prefix}Color`;
    const gradient = `${prefix}ColorGradient`;
    const image = `${prefix}Image`;
    const only = (name) => (state, value) => {
      for (const other of [color, gradient, image]) {
        if (other !== name) delete state[other];
      }
      state[name] = name === gradient ? plain(value) : value;
    };
    return {
      [color]: { set: only(color) },
      [`${prefix}Opacity`]: 1,
      [`${prefix}ColorRefFile`]: 1,
      [`${prefix}ColorRefId`]: 1,
      [gradient]: {
        get: (state, commit) => {
          if (!state[gradient]) return undefined;
          const result = live(state[gradient], gradientFields, () => {
            state[gradient] = plain(result);
            commit(gradient);
          });
          return result;
        },
        set: only(gradient),
      },
      [image]: { set: only(image) },
    };
  }

  const sides = ['strokeWidthTop', 'strokeWidthRight', 'strokeWidthBottom', 'strokeWidthLeft'];

  function setSide(state, side, value) {
    const now = sides.map((name) => state[name] ?? state.strokeWidth);
    sides.forEach((name, i) => {
      state[name] = name === side ? value : now[i];
    });
    state.strokeWidth = state.strokeWidthTop;
    if (sides.every((name) => state[name] === state.strokeWidthTop)) {
      for (const name of sides) delete state[name];
    }
  }

  const strokeFields = {
    ...paintFields('stroke'),
    strokeStyle: 1,
    strokeWidth: {
      set: (state, value) => {
        for (const name of sides) delete state[name];
        state.strokeWidth = value;
      },
    },
    strokeWidthType: {
      fixed: true,
      get: (state) =>
        sides.every((side) => (state[side] ?? state.strokeWidth) === (state.strokeWidthTop ?? state.strokeWidth))
          ? 'simple'
          : 'multiple',
    },
    strokeAlignment: 1,
    strokeCapStart: 1,
    strokeCapEnd: 1,
  };
  for (const side of sides) {
    strokeFields[side] = {
      get: (state) => state[side] ?? state.strokeWidth,
      set: (state, value) => setSide(state, side, value),
    };
  }

  const liveFields = {
    fills: paintFields('fill'),
    strokes: strokeFields,
    shadows: {
      id: 1, style: 1, offsetX: 1, offsetY: 1, blur: 1, spread: 1, hidden: 1, color: 1,
    },
    exports: { type: 1, scale: 1, suffix: 1, skipChildren: 1 },
  };

  function liveValue(ref, name, answer) {
    const fields = liveFields[name];
    if (!fields || !Array.isArray(answer)) return unpack(answer);
    return liveArray(
      unpack(answer),
      (item, save) => live(item, fields, save),
      (items) => write(ref, name, items.map((item) => item[STATE] ?? item)),
    );
  }

  // --- Objects from the app -----------------------------------------------

  // Properties to read, to read and write, and methods.
  const data =
    'getPluginData setPluginData getPluginDataKeys getSharedPluginData ' +
    'setSharedPluginData getSharedPluginDataKeys';
  const nest = 'appendChild insertChild';

  const shapeKinds = {
    board: [
      'grid flex rulerGuides variants',
      'clipContent showInViewMode guides horizontalSizing verticalSizing children',
      `${nest} addFlexLayout addGridLayout addRulerGuide removeRulerGuide isVariantContainer`,
    ],
    group: ['', 'children', `${nest} isMask makeMask removeMask`],
    boolean: ['content d commands', 'children', `${nest} toD`],
    rectangle: ['', '', ''],
    ellipse: ['', '', ''],
    image: ['', '', ''],
    'svg-raw': ['', 'children', nest],
    path: ['', 'content d commands', 'toD'],
    text: [
      'textBounds',
      'characters growType fontId fontFamily fontVariantId fontSize fontWeight ' +
        'fontStyle lineHeight letterSpacing textTransform textDecoration ' +
        'direction align verticalAlign',
      'getRange applyTypography',
    ],
  };

  const shapeMembers = [
    'id type parent parentIndex width height bounds center layoutChild layoutCell ' +
      'tokens interactions',
    'name x y blocked hidden visible proportionLock constraintsHorizontal ' +
      'constraintsVertical fixedWhenScrolling borderRadius borderRadiusTopLeft ' +
      'borderRadiusTopRight borderRadiusBottomRight borderRadiusBottomLeft ' +
      'opacity blendMode shadows blur backgroundBlur exports boardX boardY ' +
      'parentX parentY flipX flipY rotation fills strokes',
    `${data} setParentIndex isComponentInstance isComponentMainInstance ` +
      'isComponentCopyInstance isComponentRoot isComponentHead componentRefShape ' +
      'componentRoot componentHead component detach swapComponent resetOverrides ' +
      'updateMain switchVariant combineAsVariants isVariantHead resize rotate ' +
      'bringToFront bringForward sendToBack sendBackward export addInteraction ' +
      'removeInteraction applyToken clone remove waitForLayoutUpdate',
  ];

  const layout =
    'alignItems alignContent justifyItems justifyContent rowGap columnGap ' +
    'verticalPadding horizontalPadding topPadding rightPadding bottomPadding ' +
    'leftPadding paddingType horizontalSizing verticalSizing dir';
  const element = 'name path';

  const members = {
    flex: ['', `${layout} wrap`, 'remove appendChild'],
    grid: [
      'rows columns',
      layout,
      'remove addRow addRowAtIndex addColumn addColumnAtIndex removeRow ' +
        'removeColumn setColumn setRow appendChild',
    ],
    track: ['', 'type value', ''],
    layoutChild: [
      '',
      'absolute zIndex horizontalSizing verticalSizing alignSelf ' +
        'horizontalMargin verticalMargin topMargin rightMargin bottomMargin ' +
        'leftMargin marginType maxWidth maxHeight minWidth minHeight',
      '',
    ],
    layoutCell: [
      '',
      'row rowSpan column columnSpan areaName position alignSelf justifySelf',
      '',
    ],
    interaction: ['shape', 'trigger delay action', 'remove'],
    textRange: [
      'shape characters',
      'fontId fontFamily fontVariantId fontSize fontWeight fontStyle lineHeight ' +
        'letterSpacing textTransform textDecoration direction fills align ' +
        'verticalAlign',
      'applyTypography',
    ],
    page: [
      'id rulerGuides root flows',
      'name background',
      `${data} openPage remove getShapeById findShapes createFlow removeFlow addRulerGuide ` +
        'removeRulerGuide addCommentThread removeCommentThread findCommentThreads',
    ],
    flow: ['page', 'name startingBoard', 'remove'],
    rulerGuide: ['orientation', 'position board color', 'remove'],
    commentThread: [
      'seqNumber board owner',
      'position resolved',
      'findComments reply remove',
    ],
    comment: ['user owner date', 'content', 'remove'],
    file: ['id name revn features pages', '', `${data} export findVersions saveVersion validate`],
    fileVersion: ['createdBy createdAt isAutosave', 'label', 'restore remove pin'],
    library: [
      'id name colors typographies components deletedComponents tokens',
      '',
      `${data} createColor createTypography createComponent`,
    ],
    libraryColor: [
      'id libraryId',
      `${element} color opacity gradient image`,
      `${data} asFill asStroke remove`,
    ],
    libraryTypography: [
      'id libraryId',
      `${element} fontId fontFamily fontVariantId fontSize fontWeight fontStyle ` +
        'lineHeight letterSpacing textTransform',
      `${data} applyToText applyToTextRange setFont remove`,
    ],
    libraryComponent: [
      'id libraryId variants variantProps',
      `${element} annotation variantError`,
      `${data} duplicate remove restore instance mainInstance isVariant ` +
        'transformInVariant addVariant setVariantProperty',
    ],
    variants: [
      'id libraryId properties',
      '',
      'currentValues removeProperty renameProperty variantComponents addVariant addProperty',
    ],
    tokenCatalog: [
      'isEditableTokens themes sets',
      '',
      'addTheme addSet getThemeById getSetById',
    ],
    tokenSet: [
      'id tokens tokensByType',
      'name active',
      'toggleActive getTokenById addToken duplicate remove',
    ],
    tokenTheme: [
      'id externalId activeSets',
      'group name active',
      'toggleActive addSet removeSet duplicate remove',
    ],
    token: [
      'id type resolvedValue resolvedValueString',
      'name description value',
      'duplicate remove applyToShapes applyToSelected',
    ],
    font: [
      'name fontId fontFamily fontStyle fontVariantId fontWeight variants',
      '',
      'applyToText applyToRange',
    ],
    fontVariant: ['name fontVariantId fontWeight fontStyle', '', ''],
    image: ['name width height mtype id keepAspectRatio', '', 'data'],
    viewport: ['bounds', 'center zoom', 'zoomReset zoomToFitAll zoomIntoView'],
    libraryContext: [
      'local connected',
      'tokensSource',
      'availableLibraries connectLibrary',
    ],
    fontsContext: ['all', '', 'findById findByName findAllById findAllByName'],
    history: ['', '', 'undoBlockBegin undoBlockFinish'],
    storage: ['', '', 'getItem setItem removeItem getKeys'],
    location: ['baseUrl href params', '', ''],
  };

  const words = (text) => text.split(' ').filter(Boolean);

  function addMembers(target, [fixed, open, methods], refOf) {
    for (const name of [...words(fixed), ...words(open)]) {
      const isOpen = words(open).includes(name);
      Object.defineProperty(target, name, {
        enumerable: true,
        configurable: true,
        get() {
          const ref = refOf(this);
          return liveValue(ref, name, read(ref, name));
        },
        set: isOpen
          ? function (value) {
              write(refOf(this), name, value);
            }
          : undefined,
      });
    }
    for (const name of words(methods)) {
      Object.defineProperty(target, name, {
        enumerable: true,
        configurable: true,
        writable: true,
        value: function (...args) {
          return invoke(refOf(this), name, args);
        },
      });
    }
  }

  const refOf = (object) => object[REF];
  const kinds = {};

  // What `Object.keys` and copies leave out so that they do not go in circles
  // or take the whole file along. Methods are always missing there.
  const hidden = {
    shape: 'parent children variants',
    interaction: 'shape',
    page: 'root',
    flow: 'page',
    rulerGuide: 'board',
    commentThread: 'board',
    libraryComponent: 'variants',
    token: 'resolvedValue resolvedValueString',
    tokenSet: 'active tokens tokensByType',
    tokenTheme: 'active',
    tokenCatalog: 'themes sets',
  };

  // The properties exist once per kind, on the prototype. In Penpot they belong
  // to every object itself, so the proxy presents them as its own.
  function kindOf(name, base, spec) {
    const [kind] = name.split(':');
    const left = words(hidden[kind] ?? '');
    const prototype = Object.create(base.prototype ?? Object.prototype);
    addMembers(prototype, spec, refOf);
    const own = new Map(base.own);
    for (const [index, group] of spec.entries()) {
      for (const member of words(group)) {
        const { get, set, value } = Object.getOwnPropertyDescriptor(prototype, member);
        const enumerable = index < 2 && !left.includes(member);
        own.set(member, {
          ...(value ? { value, writable: true } : { get, set }),
          enumerable,
          configurable: true,
        });
      }
    }
    const keys = [...own.keys()];
    kinds[name] = {
      prototype,
      own,
      shown: keys.filter((key) => own.get(key).enumerable),
      traps: {
        ownKeys: () => keys,
        getOwnPropertyDescriptor: (target, key) =>
          own.get(key) ?? Object.getOwnPropertyDescriptor(target, key),
      },
    };
    return kinds[name];
  }

  const kindFor = (ref) => kinds[ref.t ? `${ref.k}:${ref.t}` : ref.k];

  const shapeBase = kindOf('shape', {}, shapeMembers);
  for (const [name, spec] of Object.entries(shapeKinds)) {
    kindOf(`shape:${name}`, shapeBase, spec);
  }
  for (const [name, spec] of Object.entries(members)) kindOf(name, {}, spec);

  // [k] names the kind, [t] the type of a layer.
  function proxyOf(ref) {
    const { prototype, traps } = kindFor(ref);
    const result = Object.create(prototype);
    Object.defineProperty(result, REF, { value: ref, configurable: true });
    return new Proxy(result, traps);
  }

  const single = (name) => proxyOf({ k: name });

  // --- Copies for the plugin window ----------------------------------------

  function notCloneable(value) {
    return new DOMException(`${describe(value)} could not be cloned.`, 'DataCloneError');
  }

  // Like `structuredClone`, but as JSON with short forms. The window turns it
  // back into the values.
  function serialize(value, seen = new Map()) {
    switch (typeof value) {
      case 'undefined':
        return { $u: 1 };
      case 'number':
        return Number.isFinite(value) && !Object.is(value, -0) ? value : { $n: Object.is(value, -0) ? '-0' : String(value) };
      case 'bigint':
        return { $i: String(value) };
      case 'function':
      case 'symbol':
        throw notCloneable(typeof value === 'symbol' ? value.toString() : 'function');
      case 'string':
      case 'boolean':
        return value;
    }
    if (value === null) return null;
    // The same layer is a different object every time, but counts once here.
    const identity = value[REF] ? stringify(value[REF]) : value;
    if (seen.has(identity)) return { $r: seen.get(identity) };
    seen.set(identity, seen.size);
    if (value instanceof Date) return { $d: value.getTime() };
    if (value instanceof RegExp) return { $x: [value.source, value.flags] };
    if (value instanceof ArrayBuffer) return { $b: encodeBytes(bytesOf(value)), t: 'ArrayBuffer' };
    if (ArrayBuffer.isView(value)) {
      return { $b: encodeBytes(bytesOf(value)), t: value.constructor.name };
    }
    if (value instanceof Map) {
      return { $m: [...value].map(([k, v]) => [serialize(k, seen), serialize(v, seen)]) };
    }
    if (value instanceof Set) return { $e: [...value].map((v) => serialize(v, seen)) };
    if (value instanceof Error) {
      return { $err: [value.name, value.message, value.stack ?? ''] };
    }
    if (value instanceof Promise || value instanceof WeakMap) throw notCloneable(value);
    if (Array.isArray(value)) return { $a: value.map((v) => serialize(v, seen)) };
    const result = {};
    for (const key of Object.keys(value)) result[key] = serialize(value[key], seen);
    return { $o: result };
  }

  function deserialize(value, seen = []) {
    if (!isObject(value)) return value;
    if ('$r' in value) return seen[value.$r];
    if ('$u' in value) return undefined;
    if ('$n' in value) return Number(value.$n);
    if ('$i' in value) return BigInt(value.$i);
    const keep = (made) => {
      seen.push(made);
      return made;
    };
    if ('$d' in value) return keep(new Date(value.$d));
    if ('$x' in value) return keep(new RegExp(...value.$x));
    if ('$b' in value) {
      const bytes = decodeBytes(value.$b);
      if (value.t === 'ArrayBuffer') return keep(bytes.buffer);
      const kind = viewKinds[value.t] ?? Uint8Array;
      return keep(kind === Uint8Array ? bytes : new kind(bytes.buffer));
    }
    if ('$m' in value) {
      const map = keep(new Map());
      for (const [k, v] of value.$m) map.set(deserialize(k, seen), deserialize(v, seen));
      return map;
    }
    if ('$e' in value) {
      const set = keep(new Set());
      for (const v of value.$e) set.add(deserialize(v, seen));
      return set;
    }
    if ('$err' in value) {
      const [name, message, stack] = value.$err;
      const error = keep(new Error(message));
      Object.defineProperties(error, { name: { value: name }, stack: { value: stack } });
      return error;
    }
    if ('$a' in value) {
      const list = keep([]);
      for (const v of value.$a) list.push(deserialize(v, seen));
      return list;
    }
    const result = keep({});
    for (const key of Object.keys(value.$o)) result[key] = deserialize(value.$o[key], seen);
    return result;
  }

  // --- penpot -------------------------------------------------------------

  const needFunction = (value) => {
    if (typeof value !== 'function') {
      throw new TypeError('[PENPOT PLUGIN] Expected a function');
    }
  };

  const listeners = new Map();
  const messages = [];
  let lastListener = 0;
  const context = { k: 'context' };
  const penpot = {};

  addMembers(
    penpot,
    [
      'version root currentFile currentPage currentUser activeUsers theme',
      'selection',
      'shapesColors replaceColor uploadMediaUrl uploadMediaData group ungroup ' +
        'createRectangle createBoard createEllipse createPath createBoolean ' +
        'createShapeFromSvg createShapeFromSvgWithImages createText ' +
        'generateMarkup generateStyle generateFontFaces openViewer createPage ' +
        'openPage alignHorizontal alignVertical distributeHorizontal ' +
        'distributeVertical flatten createVariantFromComponents ' +
        'waitForLayoutUpdate waitForSave closePlugin',
    ],
    () => context,
  );

  // Parts that are always there. Whether the plugin may have them is checked by
  // the app.
  for (const [name, kind] of Object.entries({
    viewport: 'viewport',
    history: 'history',
    library: 'libraryContext',
    fonts: 'fontsContext',
    localStorage: 'storage',
    location: 'location',
  })) {
    const part = single(kind);
    Object.defineProperty(penpot, name, {
      enumerable: true,
      get: () => {
        ask('part', name);
        if (name !== 'location') return part;
        // A snapshot, not an object that keeps changing.
        return { baseUrl: part.baseUrl, href: part.href, params: part.params };
      },
    });
  }

  const flagObject = {};
  for (const name of Object.keys(flags)) {
    Object.defineProperty(flagObject, name, {
      enumerable: true,
      get: () => flags[name],
      set: (value) => {
        if (typeof value === 'boolean') {
          flags[name] = value;
          ask('flag', name, value);
          return;
        }
        const error = failure({ e: String(value), code: name });
        if (flags.throwValidationErrors) throw error;
        print('error', [error.message]);
      },
    });
  }

  const isType = (type) => (shape) => shape.type === type;

  Object.assign(penpot, {
    flags: flagObject,

    ui: {
      open(name, url, options) {
        ask('ui', 'open', pack(name), pack(url), pack(options));
      },
      get size() {
        return unpack(ask('ui', 'size'));
      },
      resize(width, height) {
        ask('ui', 'resize', pack(width), pack(height));
      },
      sendMessage(message, throwOnError = false) {
        let packed;
        try {
          packed = serialize(message);
        } catch (error) {
          const text =
            'plugin sendMessage: the message could not be cloned. ' +
            'Ensure the message does not contain functions, DOM nodes, or other ' +
            'non-serializable values.';
          if (throwOnError) {
            throw new Error(`${text} Original error: ${error.message}`, { cause: error });
          }
          print('error', [text, error]);
          return;
        }
        ask('ui', 'send', packed);
      },
      onMessage(callback) {
        needFunction(callback);
        messages.push(callback);
      },
    },

    utils: {
      geometry: {
        center: (shapes) => unpack(ask('center', pack(shapes))),
      },
      types: {
        isBoard: isType('board'),
        isGroup: isType('group'),
        isMask: (shape) => shape.type === 'group' && shape.isMask(),
        isBool: isType('boolean'),
        isRectangle: isType('rectangle'),
        isPath: isType('path'),
        isText: isType('text'),
        isEllipse: isType('ellipse'),
        isSVG: isType('svg-raw'),
        isVariantContainer: (shape) => shape.type === 'board' && shape.isVariantContainer(),
        isVariantComponent: (component) => component.isVariant(),
      },
    },

    on(type, callback, props) {
      needFunction(callback);
      const id = ++lastListener;
      ask('listen', pack(type), id, pack(props));
      const symbol = Symbol(String(type));
      listeners.set(symbol, { id, callback });
      return symbol;
    },

    off(symbol) {
      const listener = listeners.get(symbol);
      if (!listener) return;
      listeners.delete(symbol);
      ask('unlisten', listener.id);
    },
  });

  // --- Environment --------------------------------------------------------

  const timers = new Map();
  let lastTimer = 0;

  function schedule(handler, delay, repeat) {
    const id = ++lastTimer;
    timers.set(id, { handler: typeof handler === 'function' ? handler : () => {}, repeat });
    ask('timer', id, Math.min(Math.max(Number(delay) || 0, 0), 2147483647), repeat);
    return id;
  }

  function unschedule(id) {
    if (timers.delete(id)) ask('untimer', id);
  }

  async function fetch(url, options = {}) {
    const headers = {};
    const given = options?.headers;
    for (const [name, value] of Array.isArray(given) ? given : Object.entries(given ?? {})) {
      headers[name] = String(value);
    }
    const body = options?.body;
    const answer = await unpack(
      ask('fetch', String(url), {
        method: String(options?.method ?? 'GET'),
        headers,
        body: body === undefined || body === null ? null : pack(typeof body === 'string' || ArrayBuffer.isView(body) || body instanceof ArrayBuffer ? body : String(body)),
      }),
    );
    return Object.freeze({
      ok: answer.ok,
      status: answer.status,
      statusText: answer.statusText,
      url: answer.url,
      text: async () => answer.body,
      json: async () => parse(answer.body),
    });
  }

  const consoleObject = {};
  for (const level of ['log', 'info', 'warn', 'error', 'debug', 'trace']) {
    consoleObject[level] = (...values) => print(level, values);
  }
  for (const name of ['group', 'groupCollapsed', 'groupEnd', 'table', 'dir', 'time', 'timeEnd', 'count', 'assert']) {
    consoleObject[name] = (...values) => {
      if (name === 'assert' && values.shift()) return;
      if (values.length) print('log', values);
    };
  }

  // The built-in environment knows no languages. This is enough for numbers and
  // days.
  const pad = (value, size = 2) => String(value).padStart(size, '0');
  const Intl = {
    NumberFormat: class {
      constructor(_, options = {}) {
        this.options = options;
      }
      format(value) {
        const { minimumFractionDigits: least = 0, maximumFractionDigits: most = Math.max(least, 3) } =
          this.options;
        let [whole, part = ''] = Math.abs(Number(value)).toFixed(most).split('.');
        while (part.length > least && part.endsWith('0')) part = part.slice(0, -1);
        if (this.options.useGrouping !== false) {
          whole = whole.replace(/\B(?=(\d{3})+(?!\d))/g, ',');
        }
        const text = part ? `${whole}.${part}` : whole;
        return Number(value) < 0 ? `-${text}` : text;
      }
    },
    DateTimeFormat: class {
      format(value) {
        const date = new Date(value ?? Date.now());
        return `${date.getMonth() + 1}/${date.getDate()}/${pad(date.getFullYear(), 4)}`;
      }
      resolvedOptions() {
        return { locale: 'en-US', timeZone: 'UTC' };
      }
    },
    Collator: class {
      compare = (a, b) => (a < b ? -1 : a > b ? 1 : 0);
    },
  };

  const environment = {
    penpot,
    fetch,
    setTimeout: (handler, delay) => schedule(handler, delay, false),
    clearTimeout: unschedule,
    setInterval: (handler, delay) => schedule(handler, delay, true),
    clearInterval: unschedule,
    structuredClone: (value) => deserialize(serialize(value)),
    console: consoleObject,
    devicePixelRatio: 1,
    Intl,
  };
  for (const [name, value] of Object.entries(environment)) {
    Object.defineProperty(globalThis, name, {
      value,
      configurable: true,
      enumerable: true,
      writable: true,
    });
  }
  // A plugin does not get this in Penpot either.
  for (const name of ['performance', 'navigator', 'queueMicrotask', 'WeakRef', 'FinalizationRegistry', 'SharedArrayBuffer']) {
    delete globalThis[name];
  }

  // --- Messages from the app ----------------------------------------------

  function run(callback, args) {
    try {
      const result = callback(...args);
      if (result instanceof Promise) {
        result.catch((error) => ask('crashed', describe(error)));
      }
    } catch (error) {
      ask('crashed', describe(error));
    }
  }

  return function receive(text) {
    const message = parse(text);
    switch (message.t) {
      case 'flags':
        Object.assign(flags, message.v);
        break;
      case 'settle': {
        const promise = pending.get(message.id);
        pending.delete(message.id);
        if (!promise) break;
        if ('e' in message || 'code' in message) {
          const error = failure(message);
          if (message.code !== undefined) print('error', [error.message]);
          promise.reject(error);
        } else {
          promise.resolve(unpack(message.v));
        }
        break;
      }
      case 'event':
        for (const { id, callback } of [...listeners.values()]) {
          if (id === message.id) run(callback, 'v' in message ? [unpack(message.v)] : []);
        }
        break;
      case 'timer': {
        const timer = timers.get(message.id);
        if (!timer) break;
        if (!timer.repeat) timers.delete(message.id);
        run(timer.handler, []);
        break;
      }
      case 'reset':
        listeners.clear();
        timers.clear();
        messages.length = 0;
        break;
      case 'ui':
        for (const callback of [...messages]) run(callback, [deserialize(message.v)]);
        break;
    }
  };
});
