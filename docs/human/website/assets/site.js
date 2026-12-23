// Tiny syntax highlighter for the code samples on this site.
// Without JavaScript the samples still read fine as plain text.
(function () {
  "use strict";

  var KEYWORDS = /^(function|fn|let|const|readonly|if|else|while|for|of|break|continue|return|unsafe|true|false|as|export|import|from|extern|struct|enum|switch|case|default|try|catch|null)$/;
  var TYPES = /^(i8|i16|i32|i64|u8|u16|u32|u64|isize|usize|bool|str|void|f32|f64|Result|Shape|Point|ParseError)$/;

  function esc(s) {
    return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
  }

  function span(cls, text) {
    return '<span class="tok-' + cls + '">' + esc(text) + "</span>";
  }

  function luma(src) {
    var re = /(\/\/[^\n]*|\/\*[\s\S]*?\*\/)|("(?:\\.|[^"\\\n])*")|(@[A-Za-z_]\w*)|(\b0x[0-9A-Fa-f_]+\b|\b0b[01_]+\b|\b\d[\d_]*(?:\.\d+)?\b)|([A-Za-z_]\w*)/g;
    var out = "";
    var last = 0;
    var m;
    while ((m = re.exec(src))) {
      out += esc(src.slice(last, m.index));
      if (m[1]) out += span("c", m[1]);
      else if (m[2]) out += span("s", m[2]);
      else if (m[3]) out += span("d", m[3]);
      else if (m[4]) out += span("n", m[4]);
      else if (KEYWORDS.test(m[5])) out += span("k", m[5]);
      else if (TYPES.test(m[5])) out += span("t", m[5]);
      else out += esc(m[5]);
      last = re.lastIndex;
    }
    return out + esc(src.slice(last));
  }

  function shell(src) {
    return src.split("\n").map(function (line) {
      var i = line.indexOf("#");
      if (i === 0 || (i > 0 && /\s/.test(line[i - 1]))) {
        return esc(line.slice(0, i)) + span("c", line.slice(i));
      }
      return esc(line);
    }).join("\n");
  }

  function toml(src) {
    return src.split("\n").map(function (line) {
      if (/^\s*#/.test(line)) return span("c", line);
      if (/^\s*\[.*\]\s*$/.test(line)) return span("k", line);
      var m = line.match(/^(\s*[\w.]+)(\s*=\s*)(.*)$/);
      if (m) {
        var v = /^".*"$/.test(m[3]) ? span("s", m[3]) : span("n", m[3]);
        return span("t", m[1]) + esc(m[2]) + v;
      }
      return esc(line);
    }).join("\n");
  }

  function output(src) {
    return src.split("\n").map(function (line) {
      if (/^\$ /.test(line)) return span("dim", "$ ") + esc(line.slice(2));
      var m = line.match(/^(error(?:\[E\d+\])?:)(.*)$/);
      if (m) return span("err", m[1]) + esc(m[2]);
      var caret = line.match(/^(\s*\|\s*)(\^+)\s*$/);
      if (caret) return span("dim", caret[1]) + span("err", caret[2]);
      if (/^\s*(-->|\|)/.test(line)) return span("dim", line);
      var src = line.match(/^(\s*\d+\s\|)(.*)$/);
      if (src) return span("dim", src[1]) + esc(src[2]);
      if (/^\s*(caused by|defined at|used by|help \/ what you can do):/.test(line)) {
        var k = line.indexOf(":") + 1;
        return span("dim", line.slice(0, k)) + esc(line.slice(k));
      }
      if (/^(OK:|Compiled ->|Created )/.test(line)) return span("ok", line);
      return esc(line);
    }).join("\n");
  }

  var langs = { luma: luma, sh: shell, toml: toml, out: output };

  var blocks = document.querySelectorAll("pre > code[class*='lang-']");
  for (var i = 0; i < blocks.length; i++) {
    var el = blocks[i];
    var lang = (el.className.match(/lang-(\w+)/) || [])[1];
    if (langs[lang]) el.innerHTML = langs[lang](el.textContent);
  }
})();
