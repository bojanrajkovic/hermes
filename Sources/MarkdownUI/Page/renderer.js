// The page side of MarkdownUI. Swift calls `Hermes.render(payload)`, and `Hermes.reset()` before
// another view uses the page. The page posts messages back through `window.webkit.messageHandlers.hermes`.
//
// payload: {
//   mode: 'document' | 'diff',
//   markdown,            // document mode
//   old, new,            // diff mode
//   baseURL,             // string or null; relative links and images resolve against it
//                        // (images under a file: base load from local/, and images attached on
//                        // github.com load from the relative path github.com/; see BundleSchemeHandler)
//   markers,             // diff mode: {line: comment count}
//   comments,            // diff mode: false hides the "+" button that starts a comment
//   fit,                 // true when the host sizes the view to its content
//   render               // the payload number, which each height message includes
// }
//
// messages: {type: 'ready'} | {type: 'link', url}
//         | {type: 'height', value, width, render}   // width: the page's width when it had that height
//         | {type: 'comment', start, end} | {type: 'marker', line}
//         | {type: 'scroll', top}   // fit only: an in-page link's target, in points from the top
var Hermes = (function () {
  'use strict';

  var content = document.getElementById('content');
  var darkQuery = window.matchMedia('(prefers-color-scheme: dark)');
  var md = MDCore.createMarkdown({
    markdownit: window.markdownit,
    taskLists: window.markdownitTaskLists,
    footnote: window.markdownitFootnote,
    anchor: window.markdownItAnchor,
    emoji: window.markdownitEmoji,
    hljs: window.hljs
  });

  var baseURL = null;       // Base for the render in progress.
  var lastKey = null;       // Identifies the rendered content, to skip rebuilding it.
  var lastPayload = null;
  var lastRender = Promise.resolve(); // Settles when the diagrams of the last rebuild are drawn.
  var diagrams = {};        // Mermaid SVG by theme and source, so a re-render does not flicker.
  var diagramCount = 0;
  var mermaidLoading = null; // Settles when the Mermaid library is loaded and set up.

  // Marks the diff markup this page generates; see MDCore.renderDiff.
  var mark = Array.prototype.map.call(crypto.getRandomValues(new Uint8Array(16)), function (byte) {
    return byte.toString(16);
  }).join('');

  function post(message) {
    window.webkit.messageHandlers.hermes.postMessage(message);
  }

  // Resolve relative links and images while the nodes are still in DOMPurify's
  // inert document, so nothing loads from the unresolved URL.
  DOMPurify.addHook('afterSanitizeAttributes', function (node) {
    if (!node.getAttribute) return;

    // Raw HTML must not restyle or cover the page, or pass for diff markup
    // with made-up line numbers. github.com drops these attributes as well.
    var style = node.getAttribute('style');
    if (style && !/^text-align:(left|center|right)$/.test(style)) node.removeAttribute('style'); // markdown-it aligns table cells this way
    if (node.getAttribute('data-md') !== mark) {
      ['data-md', 'data-start', 'data-end', 'data-line'].forEach(function (name) { node.removeAttribute(name); });
      var classes = node.getAttribute('class');
      if (classes && /(^|\s)md-/.test(classes)) {
        node.setAttribute('class', classes.split(/\s+/).filter(function (name) { return name.indexOf('md-') !== 0; }).join(' '));
      }
    }

    if (!baseURL) return;
    ['href', 'src'].forEach(function (name) {
      var value = node.getAttribute(name);
      if (!value || value.charAt(0) === '#') return;
      try {
        var url = new URL(value, baseURL);
        node.setAttribute(name, name === 'src' && node.nodeName === 'IMG' && (localImage(url) || attachedImage(url)) || url.href);
      } catch (e) { /* leave an unparsable URL as written */ }
    });
  });

  // The page cannot load file: URLs. Swift serves the images under a local
  // base directory at local/<path from that directory>.
  function localImage(url) {
    var directory = new URL('.', baseURL);
    if (url.protocol !== 'file:' || directory.protocol !== 'file:' || url.pathname.indexOf(directory.pathname) !== 0) return null;
    return 'local/' + url.pathname.slice(directory.pathname.length);
  }

  // An image attached in a private repository loads only from a signed URL that
  // expires after 5 minutes. Swift requests the signed URL when the page
  // loads the image from the relative path github.com/<path>. An attachment's path is /user-attachments/assets/<id>
  // or the older /<owner>/<repo>/assets/<id>.
  function attachedImage(url) {
    if (url.origin !== 'https://github.com' || !/^\/(user-attachments|[^/]+\/[^/]+)\/assets\//.test(url.pathname)) return null;
    return 'github.com' + url.pathname + url.search;
  }

  function sanitize(html) {
    return DOMPurify.sanitize(html, {
      RETURN_DOM_FRAGMENT: true,
      FORBID_TAGS: ['style', 'form', 'button', 'textarea', 'select', 'dialog'],
      FORBID_ATTR: ['srcset']
    });
  }

  function theme() {
    return darkQuery.matches ? 'dark' : 'default';
  }

  function setUpMermaid() {
    if (!window.mermaid) return;
    mermaid.initialize({
      startOnLoad: false,
      securityLevel: 'strict',
      theme: theme(),
      fontFamily: '-apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif'
    });
  }

  function diagramElement(svg) {
    var div = document.createElement('div');
    div.className = 'mermaid-diagram';
    div.innerHTML = svg; // Mermaid sanitizes its own output at securityLevel 'strict'.
    return div;
  }

  // Swaps cached diagrams in before the fragment is attached.
  function insertCachedDiagrams(root) {
    root.querySelectorAll('pre.mermaid-src').forEach(function (pre) {
      var svg = diagrams[theme() + '\n' + pre.textContent];
      if (svg) pre.replaceWith(diagramElement(svg));
    });
  }

  // Mermaid is most of the bundle, so it loads with the first diagram: a
  // comment without one costs a small page.
  function loadMermaid() {
    if (!mermaidLoading) {
      mermaidLoading = new Promise(function (resolve, reject) {
        var script = document.createElement('script');
        script.src = 'vendor/mermaid.min.js';
        script.onload = resolve;
        script.onerror = function () { reject(new Error('the Mermaid library did not load')); };
        document.head.appendChild(script);
      }).then(setUpMermaid);
    }
    return mermaidLoading;
  }

  function renderDiagrams() {
    var sources = content.querySelectorAll('pre.mermaid-src');
    if (sources.length === 0) return Promise.resolve();
    return loadMermaid().then(function () { return drawDiagrams(sources); });
  }

  function drawDiagrams(sources) {
    var jobs = Array.prototype.map.call(sources, function (pre) {
      var source = pre.textContent, key = theme() + '\n' + source, id = 'mermaid-' + (++diagramCount);
      return mermaid.render(id, source).then(function (result) {
        diagrams[key] = result.svg;
        if (pre.isConnected) pre.replaceWith(diagramElement(result.svg));
      }).catch(function (error) {
        // Mermaid leaves its error drawing in the body. Show the source instead.
        var stray = document.getElementById('d' + id);
        if (stray) stray.remove();
        if (!pre.isConnected) return;
        pre.className = '';
        var note = document.createElement('p');
        note.className = 'mermaid-error';
        note.textContent = 'Mermaid: ' + String(error && error.message || error).split('\n')[0];
        pre.before(note);
      });
    });
    return Promise.all(jobs).then(function () {});
  }

  // ---- diff affordances ----------------------------------------------------

  var addButton = document.createElement('button');
  addButton.className = 'md-add';
  addButton.textContent = '+';
  addButton.title = 'Comment on this block';

  function unitRange(unit) {
    return { start: Number(unit.dataset.start), end: Number(unit.dataset.end) };
  }

  function applyMarkers(markers) {
    content.querySelectorAll('.md-badge').forEach(function (badge) { badge.remove(); });
    var units = content.querySelectorAll('[data-start]');
    units.forEach(function (unit) { unit.style.removeProperty('--md-badges'); });
    MDCore.assignMarkers(Array.prototype.map.call(units, unitRange), markers || {}).forEach(function (marker) {
      var badge = document.createElement('button');
      badge.className = 'md-badge';
      badge.textContent = String(marker.count);
      badge.dataset.line = String(marker.line);
      badge.title = marker.count === 1 ? '1 comment' : marker.count + ' comments';
      // A block with several commented lines stacks their badges and grows to fit them.
      var unit = units[marker.unit], index = unit.querySelectorAll(':scope > .md-badge').length;
      badge.style.setProperty('--md-badge-index', index);
      if (index > 0) unit.style.setProperty('--md-badges', index + 1);
      unit.appendChild(badge);
    });
  }

  content.addEventListener('mouseover', function (event) {
    if (!document.body.classList.contains('diff') || lastPayload.comments === false) return;
    var unit = event.target.closest('[data-start]');
    if (unit && addButton.parentNode !== unit) unit.appendChild(addButton);
  });

  document.documentElement.addEventListener('mouseleave', function () {
    addButton.remove();
  });

  document.addEventListener('click', function (event) {
    var badge = event.target.closest('.md-badge');
    if (badge) {
      post({ type: 'marker', line: Number(badge.dataset.line) });
      return;
    }
    if (event.target === addButton) {
      var range = unitRange(addButton.parentNode);
      post({ type: 'comment', start: range.start, end: range.end });
      return;
    }

    var link = event.target.closest('a[href]');
    var image = event.target.closest('img');
    if (image && !link && image.currentSrc) {
      post({ type: 'image', url: image.currentSrc });
      return;
    }
    if (!link) return;
    event.preventDefault();
    var href = link.getAttribute('href');
    if (href.charAt(0) === '#') {
      var target = document.getElementById(decodeURIComponent(href.slice(1)));
      if (!target) return;
      // Sized to content, the page has nothing to scroll: the host scrolls instead.
      if (lastPayload && lastPayload.fit) post({ type: 'scroll', top: target.getBoundingClientRect().top + window.scrollY });
      else target.scrollIntoView();
    } else {
      post({ type: 'link', url: link.href });
    }
  });

  // ---- rendering -----------------------------------------------------------

  /// Renders a payload in place. Resolves when the diagrams are drawn.
  /// The same content with different markers only redraws the badges.
  function render(payload) {
    lastPayload = payload;
    var diff = payload.mode === 'diff';
    document.body.classList.toggle('diff', diff);
    document.body.classList.toggle('fit', !!payload.fit);

    var key = JSON.stringify([payload.mode, payload.markdown, payload.old, payload.new, payload.baseURL, theme()]);
    if (key === lastKey) {
      if (diff) applyMarkers(payload.markers);
      return lastRender;
    }
    lastKey = key;

    baseURL = payload.baseURL || null;
    var html = diff ? MDCore.renderDiff(md, payload.old, payload.new, mark) : md.render(payload.markdown);
    var fragment = sanitize(html);
    insertCachedDiagrams(fragment);
    content.replaceChildren(fragment);
    if (diff) applyMarkers(payload.markers);
    lastRender = renderDiagrams();
    return lastRender;
  }

  darkQuery.addEventListener('change', function () {
    setUpMermaid();
    if (lastPayload) render(lastPayload);
  });

  // The content element's height depends only on the view's width, so the
  // host can resize the view to it without causing another change.
  function postHeight() {
    // Don't report the height of an empty page. The host uses its initial height until the first render.
    if (!lastPayload) return;
    // `window.innerWidth` can already be the view's new width while the layout still has the old one.
    var width = document.documentElement.clientWidth;
    var isLoadingImages = Array.from(content.querySelectorAll('img')).some(function (image) { return !image.complete; });
    post({
      type: 'height', value: Math.ceil(content.getBoundingClientRect().height), width: width, render: lastPayload.render,
      isLoadingImages: isLoadingImages
    });
  }
  new ResizeObserver(postHeight).observe(content);
  // The ResizeObserver doesn't fire when an image fails to load or has a fixed size, because the content's size
  // doesn't change. These listeners post the height instead.
  content.addEventListener('load', postHeight, true);
  content.addEventListener('error', postHeight, true);

  post({ type: 'ready' });

  return {
    render: function (payload) {
      var drawn = render(payload);
      // The observer reports only changes, and a reused page can have the same height as before.
      postHeight();
      return drawn;
    },
    // Empties the page, so a reused web view doesn't show the previous Markdown.
    reset: function () {
      lastPayload = null;
      lastKey = null;
      content.replaceChildren();
      window.scrollTo(0, 0);
    }
  };
})();
