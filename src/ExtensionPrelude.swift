import Foundation

/// The JavaScript that runs before every extension's `index.js`.
///
/// Written for Jot from the publicly observable *shape* of the Antinote
/// extension API (constructor names and their fields), so that simple
/// extensions written against that shape load unmodified. No third-party
/// source was copied; see BACKLOG.md "Antinote-format extensions".
///
/// Globals it defines:
/// - `Extension({name, version, author, category, dataScope})`
/// - `Command({name, parameters, type, helpText, aliases, execute, extension})`
///   Every constructed Command registers itself. `execute` may be passed in
///   the options or assigned afterwards (`cmd.execute = function (payload) {}`).
/// - `Parameter({type, name, helpText, default, required})`
///   types: string, paragraph, int, float, bool, expression.
/// - `ReturnObject({status, message, payload})` (positional
///   `ReturnObject(status, message, payload)` is accepted too).
/// - `Preference({...})` and `getExtensionPreference()`: accepted and ignored
///   in v1 (`getExtensionPreference` always returns `undefined`).
/// - `console.log/info/debug/warn/error`, routed to the host's log callback.
///
/// `Command.prototype.getParsedParams(payload)` maps `payload.parameters`
/// (strings) onto the declared parameters by position:
/// - empty/missing value: the parameter's `default` if it has one; otherwise
///   throws `Missing required parameter "x"` when `required`, else `undefined`.
/// - string: unchanged. paragraph: unchanged; when it is the last declared
///   parameter it also absorbs any extra arguments, rejoined with ", ", so
///   free text containing commas survives the comma split.
/// - int: must look like an integer, else throws.
/// - float: `Number`, falling back to `parseFloat`; NaN throws.
/// - expression: v1 does NOT evaluate expressions; it is `parseFloat` of the
///   text (so "12.5kg" gives 12.5, "2+3" gives 2). NaN throws.
/// - bool: true/yes/on/1 and false/no/off/0 (case-insensitive), else throws.
///
/// The `__jot*` helpers at the bottom are the host's entry points; they are
/// non-writable so an extension can't accidentally shadow them.
enum ExtensionPrelude {
    static let source: String = #"""
(function (global) {
  'use strict';

  var commands = [];
  var hostLog = typeof global.__jotLog === 'function' ? global.__jotLog : null;
  try { delete global.__jotLog; } catch (e) {}

  function options(o) { return (o !== null && typeof o === 'object') ? o : {}; }
  function str(v, fallback) { return (v === undefined || v === null) ? fallback : String(v); }

  // ---- console -------------------------------------------------------------
  function describe(v) {
    if (typeof v === 'string') { return v; }
    if (v instanceof Error) { return String(v); }
    try {
      var j = JSON.stringify(v);
      return j === undefined ? String(v) : j;
    } catch (e) { return String(v); }
  }
  function logger(level) {
    return function () {
      if (!hostLog) { return; }
      var parts = [];
      for (var i = 0; i < arguments.length; i++) { parts.push(describe(arguments[i])); }
      hostLog(level, parts.join(' '));
    };
  }
  global.console = {
    log: logger('log'), info: logger('info'), debug: logger('debug'),
    warn: logger('warn'), error: logger('error')
  };

  // ---- Extension -----------------------------------------------------------
  function Extension(opts) {
    var o = options(opts);
    this.name = str(o.name, '');
    this.version = str(o.version, '');
    this.author = str(o.author, '');
    this.category = str(o.category, '');
    this.dataScope = str(o.dataScope, 'full');
    this.commands = [];
  }
  Extension.prototype.register = function (cmd) {
    if (cmd instanceof Command && this.commands.indexOf(cmd) < 0) {
      this.commands.push(cmd);
      cmd.extension = this;
    }
    return cmd;
  };

  // ---- Parameter -----------------------------------------------------------
  function Parameter(opts) {
    var o = options(opts);
    this.type = str(o.type, 'string');
    this.name = str(o.name, '');
    this.helpText = str(o.helpText, '');
    this['default'] = o['default'];
    this.required = !!o.required;
  }

  // ---- Preference (v1: accepted, ignored) ----------------------------------
  function Preference(opts) {
    var o = options(opts);
    for (var k in o) { if (Object.prototype.hasOwnProperty.call(o, k)) { this[k] = o[k]; } }
  }
  function getExtensionPreference() { return undefined; }

  // ---- ReturnObject --------------------------------------------------------
  function ReturnObject(a, b, c) {
    if (typeof a === 'string') {
      this.status = a; this.message = b; this.payload = c;
    } else {
      var o = options(a);
      this.status = o.status; this.message = o.message; this.payload = o.payload;
    }
  }

  // ---- Command -------------------------------------------------------------
  function Command(opts) {
    var o = options(opts);
    this.name = str(o.name, '');
    this.parameters = Array.isArray(o.parameters) ? o.parameters : [];
    this.type = str(o.type, 'replaceLine');
    this.helpText = str(o.helpText, '');
    this.aliases = Array.isArray(o.aliases) ? o.aliases.map(String) : [];
    if (typeof o.execute === 'function') { this.execute = o.execute; }
    this.extension = null;
    commands.push(this);
    if (o.extension instanceof Extension) { o.extension.register(this); }
  }
  Command.prototype.execute = function () {
    return new ReturnObject({ status: 'error', message: 'Command "' + this.name + '" has no execute function' });
  };

  function coerce(p, text) {
    var name = p.name || 'parameter';
    switch (p.type) {
      case 'int':
        if (!/^[+-]?\d+$/.test(text)) { throw new Error('Parameter "' + name + '" must be a whole number'); }
        return parseInt(text, 10);
      case 'float': {
        var n = Number(text);
        if (isNaN(n)) { n = parseFloat(text); }
        if (isNaN(n)) { throw new Error('Parameter "' + name + '" must be a number'); }
        return n;
      }
      case 'expression': {
        var e = parseFloat(text);
        if (isNaN(e)) { throw new Error('Parameter "' + name + '" must be a number'); }
        return e;
      }
      case 'bool': {
        var t = text.toLowerCase();
        if (t === 'true' || t === 'yes' || t === 'on' || t === '1') { return true; }
        if (t === 'false' || t === 'no' || t === 'off' || t === '0') { return false; }
        throw new Error('Parameter "' + name + '" must be true or false');
      }
      default:
        return text;
    }
  }

  Command.prototype.getParsedParams = function (payload) {
    var raw = (payload && Array.isArray(payload.parameters)) ? payload.parameters : [];
    var declared = this.parameters;
    var out = [];
    for (var i = 0; i < declared.length; i++) {
      var p = (declared[i] instanceof Parameter) ? declared[i] : new Parameter(declared[i]);
      var v = raw[i];
      if (p.type === 'paragraph' && i === declared.length - 1 && raw.length > i + 1) {
        v = raw.slice(i).map(String).join(', ');
      }
      var missing = v === undefined || v === null || String(v).trim() === '';
      if (missing) {
        if (p['default'] !== undefined) { out.push(p['default']); continue; }
        if (p.required) { throw new Error('Missing required parameter "' + (p.name || ('#' + (i + 1))) + '"'); }
        out.push(undefined);
        continue;
      }
      out.push(coerce(p, String(v)));
    }
    return out;
  };

  // ---- host entry points ---------------------------------------------------
  function find(name) {
    for (var i = 0; i < commands.length; i++) {
      var c = commands[i];
      if (c.name === name || c.aliases.indexOf(name) >= 0) { return c; }
    }
    return null;
  }
  function text(v) {
    if (v === undefined || v === null) { return ''; }
    if (typeof v === 'string') { return v; }
    if (typeof v === 'object') {
      try { var j = JSON.stringify(v); return j === undefined ? String(v) : j; } catch (e) { return String(v); }
    }
    return String(v);
  }
  function kindFor(type) {
    if (type === 'insert') { return 'insertAfterLine'; }
    if (type === 'replaceAll') { return 'replaceAll'; }
    if (type === 'openURL') { return 'unsupported'; }
    return 'replaceLine';
  }
  function normalize(r, cmd) {
    if (typeof r === 'string' || typeof r === 'number' || typeof r === 'boolean') {
      return { kind: kindFor(cmd.type), text: String(r) };
    }
    if (r !== null && typeof r === 'object' && 'status' in r) {
      var status = String(r.status).toLowerCase();
      if (status === 'success') {
        var kind = kindFor(cmd.type);
        if (kind === 'unsupported') { return { kind: 'failure', text: 'Result type "openURL" is not supported' }; }
        return { kind: kind, text: text(r.payload) };
      }
      return { kind: 'failure', text: str(r.message, '') || 'Command failed' };
    }
    if (r === undefined || r === null) { return { kind: 'failure', text: 'Command returned nothing' }; }
    return { kind: 'failure', text: 'Command returned an unexpected value' };
  }

  function hidden(name, value) {
    Object.defineProperty(global, name, { value: value, writable: false, enumerable: false, configurable: false });
  }
  hidden('__jotCommandList', function () {
    return commands.map(function (c) {
      return { name: c.name, aliases: c.aliases.slice(), type: c.type, helpText: c.helpText };
    });
  });
  hidden('__jotInvoke', function (name, payload) {
    var cmd = find(name);
    if (!cmd) { return { kind: 'failure', text: 'Command "' + name + '" is not defined' }; }
    return normalize(cmd.execute(payload), cmd);
  });

  global.Extension = Extension;
  global.Command = Command;
  global.Parameter = Parameter;
  global.ReturnObject = ReturnObject;
  global.Preference = Preference;
  global.getExtensionPreference = getExtensionPreference;
})(this);
"""#
}
