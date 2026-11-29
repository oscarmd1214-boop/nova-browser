/* NOVA Browser — interface de la fenêtre (barre d'onglets, barre d'adresse, vue des onglets). */
(function () {
  'use strict';
  var $ = function (id) { return document.getElementById(id); };
  var st = { tabs: [], activeId: null };
  var thumbs = {};
  var editing = false;
  var sugg = [], suggIdx = -1, overlayOn = false;
  var call = function (m, a) { return Nova.call(m, a); };
  document.addEventListener('error', function (e) { if (e.target && e.target.tagName === 'IMG') e.target.style.visibility = 'hidden'; }, true);

  function svgClose() { return '<svg viewBox="0 0 24 24"><path d="m7 7 10 10M17 7 7 17"/></svg>'; }
  function favIcon(t) {
    if (t.favicon && /^https?:/.test(t.favicon)) return '<img src="' + Nova.esc(t.favicon) + '">';
    if (!t.url) return '<img src="../../shared/pages/logo.svg">';
    return Nova.favicon(t.url, t.title);
  }
  function hostLabel(u) { try { var x = new URL(u); return x.protocol === 'nova:' ? 'nova://' + x.host : x.hostname.replace(/^www\./, ''); } catch (e) { return u; } }

  function render() {
    var active = st.tabs.filter(function (t) { return t.id === st.activeId; })[0];
    $('tabs').innerHTML = st.tabs.map(function (t) {
      return '<div class="tab' + (t.id === st.activeId ? ' active' : '') + (t.private ? ' private' : '') + '" data-id="' + t.id + '" title="' + Nova.esc(t.title) + '" role="tab">' +
        '<span class="fi">' + (t.loading ? '<span class="spin"></span>' : favIcon(t)) + '</span><span class="ti">' + Nova.esc(t.title) + '</span>' +
        '<button class="cl" data-close="' + t.id + '" title="' + Nova.esc(Nova.t('ui.closeTab')) + '">' + svgClose() + '</button></div>';
    }).join('');
    document.body.classList.toggle('loading', !!(active && active.loading));
    $('chrome').classList.toggle('private', !!(active && active.private));
    $('backBtn').disabled = !st.canBack; $('fwdBtn').disabled = !st.canForward;
    var url = active ? active.url : '';
    if (!editing) {
      $('addrInput').value = url;
      $('addrHost').textContent = url ? hostLabel(url) : '';
      $('addr').classList.toggle('raw', !url);
    }
    $('addr').classList.toggle('secure', !!st.secure);
    var blocked = active ? active.blocked : 0;
    $('shieldCount').textContent = blocked > 0 ? (blocked > 99 ? '99+' : blocked) : '';
    $('shieldBtn').classList.toggle('off', !!st.allowed || st.internal);
    $('shieldBtn').style.visibility = st.internal ? 'hidden' : 'visible';
    $('starBtn').classList.toggle('on', !!st.bookmarked);
    $('starBtn').classList.toggle('hidden', !url || /^nova:/.test(url));
    $('starBtn').title = Nova.t(st.bookmarked ? 'ui.removeBookmark' : 'ui.addBookmark');
    $('dlBtn').classList.toggle('active', st.downloadsActive > 0);
    if (!$('overview').hidden) renderOverview();
  }

  function renderOverview() {
    $('ovGrid').innerHTML = st.tabs.map(function (t, i) {
      var th = thumbs[t.id];
      return '<div class="card' + (t.id === st.activeId ? ' active' : '') + (t.private ? ' private' : '') + '" data-id="' + t.id + '" style="animation-delay:' + (i * 0.03) + 's">' +
        '<div class="hd"><span class="fi">' + favIcon(t) + '</span><span class="ti">' + Nova.esc(t.title) + '</span><button class="cl" data-close="' + t.id + '">' + svgClose() + '</button></div>' +
        '<div class="th"' + (th ? ' style="background-image:url(\'' + th + '\')"' : '') + '>' + (th ? '' : '<span class="big">' + favIcon(t) + '</span>') + '</div></div>';
    }).join('');
  }

  // ---------- Barre d'adresse et suggestions ----------
  function setOverlay(on) {
    if (on === overlayOn) return;
    overlayOn = on;
    call('ui.overlay', { on: on });
  }
  function closeSuggest() { $('suggest').hidden = true; sugg = []; suggIdx = -1; var b = $('suggestBackdrop'); if (b) b.remove(); setOverlay(false); }
  function showSuggest(list) {
    sugg = list; suggIdx = list.length ? 0 : -1;
    if (!list.length) { closeSuggest(); return; }
    var r = $('addr').getBoundingClientRect();
    var box = $('suggest');
    box.style.left = r.left + 'px'; box.style.top = (r.bottom + 6) + 'px'; box.style.width = r.width + 'px';
    box.innerHTML = list.map(function (s, i) {
      return '<div class="sg' + (i === suggIdx ? ' sel' : '') + '" data-i="' + i + '"><span class="ic">' + (s.search ? '<svg viewBox="0 0 24 24"><circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/></svg>' : Nova.favicon(s.url, s.title)) +
        '</span><span class="tx"><span class="tt">' + Nova.esc(s.title) + '</span><span class="u">' + Nova.esc(s.sub || '') + '</span></span></div>';
    }).join('');
    if (!$('suggestBackdrop')) { var b = document.createElement('div'); b.id = 'suggestBackdrop'; b.onmousedown = function (e) { e.preventDefault(); $('addrInput').blur(); }; document.body.appendChild(b); }
    box.hidden = false;
    setOverlay(true);
  }
  var suggSeq = 0;
  function updateSuggest() {
    var q = $('addrInput').value.trim();
    if (!q) { closeSuggest(); return; }
    var seq = ++suggSeq;
    Promise.all([call('getHistory', { q: q, limit: 30 }), call('getBookmarks')]).then(function (r) {
      if (seq !== suggSeq || !editing) return;
      var ql = q.toLowerCase(), seen = {}, out = [];
      var engine = (Nova.state.settings.searchEngine || 'google');
      var engineName = { google: 'Google', bing: 'Bing', duckduckgo: 'DuckDuckGo', ecosia: 'Ecosia' }[engine];
      var target = Nova.toUrl(q, engine);
      if (target && target.indexOf(q.replace(/^https?:\/\//, '')) >= 0 && !/\s/.test(q) && /\./.test(q)) out.push({ title: q, sub: '', url: target });
      out.push({ title: q, sub: '— ' + engineName, url: Nova.searchUrl(engine, q), search: true });
      (r[1] || []).concat(r[0] || []).forEach(function (h) {
        if (out.length >= 8 || seen[h.url]) return;
        if ((h.title + ' ' + h.url).toLowerCase().indexOf(ql) < 0) return;
        seen[h.url] = 1; out.push({ title: h.title || h.url, sub: hostLabel(h.url), url: h.url });
      });
      showSuggest(out);
    });
  }
  function go(url, newTab) { editing = false; closeSuggest(); $('addrInput').blur(); call('ui.navigate', { input: url, newTab: newTab }); }

  $('addrInput').addEventListener('focus', function () {
    editing = true; $('addr').classList.add('focus');
    var a = st.tabs.filter(function (t) { return t.id === st.activeId; })[0];
    $('addrInput').value = a ? a.url : '';
    setTimeout(function () { $('addrInput').select(); }, 0);
  });
  $('addrInput').addEventListener('blur', function () { editing = false; $('addr').classList.remove('focus'); setTimeout(closeSuggest, 120); render(); });
  $('addrInput').addEventListener('input', updateSuggest);
  $('addrInput').addEventListener('keydown', function (e) {
    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      if (!sugg.length) return; e.preventDefault();
      suggIdx = (suggIdx + (e.key === 'ArrowDown' ? 1 : -1) + sugg.length) % sugg.length;
      document.querySelectorAll('#suggest .sg').forEach(function (el, i) { el.classList.toggle('sel', i === suggIdx); });
    } else if (e.key === 'Enter') {
      e.preventDefault();
      var v = $('addrInput').value.trim(); if (!v) return;
      if (sugg.length && suggIdx > 0) go(sugg[suggIdx].url, e.altKey); else go(v, e.altKey);
    } else if (e.key === 'Escape') {
      e.preventDefault(); closeSuggest(); $('addrInput').blur(); call('ui.focusPage');
    }
  });
  $('suggest').addEventListener('mousedown', function (e) { var s = e.target.closest('.sg'); if (s) { e.preventDefault(); go(sugg[Number(s.getAttribute('data-i'))].url); } });

  // ---------- Boutons ----------
  function btnPos(el) { var r = el.getBoundingClientRect(); return { x: r.left, y: r.bottom + 4 }; }
  $('backBtn').onclick = function () { call('ui.back'); };
  $('fwdBtn').onclick = function () { call('ui.forward'); };
  $('reloadBtn').onclick = function () { call(document.body.classList.contains('loading') ? 'ui.stop' : 'ui.reload'); };
  $('newTabBtn').onclick = function () { call('ui.newTab'); };
  $('menuBtn').onclick = function () { var p = btnPos($('menuBtn')); call('ui.menu', p); };
  $('shieldBtn').onclick = function () { var p = btnPos($('shieldBtn')); call('ui.shield', p); };
  $('starBtn').onclick = function () { call('ui.bookmark'); };
  $('dlBtn').onclick = function () { call('ui.openInternal', { page: 'downloads' }); };
  $('overviewBtn').onclick = function () { call('ui.overview', { open: true }); };
  $('ovDone').onclick = function () { call('ui.overview', { open: false }); };
  $('ovNew').onclick = function () { call('ui.newTab'); };
  $('ovPrivate').onclick = function () { call('ui.newTab', { private: true }); };
  $('tabs').addEventListener('mousedown', function (e) {
    var cl = e.target.closest('[data-close]');
    var tab = e.target.closest('.tab');
    if (e.button === 1 && tab) { e.preventDefault(); call('ui.closeTab', { id: Number(tab.getAttribute('data-id')) }); return; }
    if (cl) return;
    if (tab && e.button === 0) call('ui.activate', { id: Number(tab.getAttribute('data-id')) });
  });
  document.addEventListener('click', function (e) {
    var cl = e.target.closest('[data-close]');
    if (cl) { e.stopPropagation(); call('ui.closeTab', { id: Number(cl.getAttribute('data-close')) }); return; }
    var card = e.target.closest('.card');
    if (card) call('ui.activate', { id: Number(card.getAttribute('data-id')) });
  });
  $('tabstrip').addEventListener('dblclick', function (e) { if (e.target === $('tabstrip') || e.target.classList.contains('drag-fill')) call('ui.newTab'); });

  // ---------- Recherche dans la page ----------
  function openFind() { $('findbar').hidden = false; $('findInput').focus(); $('findInput').select(); reportHeight(); }
  function closeFind() { $('findbar').hidden = true; $('findCount').textContent = ''; call('ui.findStop'); reportHeight(); }
  $('findInput').addEventListener('input', function () { var v = $('findInput').value; if (v) call('ui.find', { text: v }); else { $('findCount').textContent = ''; call('ui.findStop'); } });
  $('findInput').addEventListener('keydown', function (e) {
    if (e.key === 'Enter') call('ui.find', { text: $('findInput').value, forward: !e.shiftKey, next: true });
    if (e.key === 'Escape') closeFind();
  });
  $('findNext').onclick = function () { call('ui.find', { text: $('findInput').value, forward: true, next: true }); };
  $('findPrev').onclick = function () { call('ui.find', { text: $('findInput').value, forward: false, next: true }); };
  $('findDone').onclick = closeFind;

  var toastTimer;
  function toast(msg) { var t = $('toast'); t.textContent = msg; t.classList.add('show'); clearTimeout(toastTimer); toastTimer = setTimeout(function () { t.classList.remove('show'); }, 2200); }

  function reportHeight() { call('ui.layout', { height: $('chrome').getBoundingClientRect().height }); }
  new ResizeObserver(reportHeight).observe($('chrome'));

  Nova.on('tabs', function (d) { st = d; render(); });
  Nova.on('toast', toast);
  Nova.on('focusAddress', function () { if ($('overview').hidden) { $('addrInput').focus(); } });
  Nova.on('find:open', openFind);
  Nova.on('find', function (r) { $('findCount').textContent = r.total ? Nova.t('ui.findResult', { a: r.active, b: r.total }) : Nova.t('ui.findNone'); });
  Nova.on('overview', function (d) {
    if (d.open) { thumbs = d.thumbs || {}; $('overview').hidden = false; renderOverview(); }
    else { $('overview').hidden = true; }
  });
  Nova.on('i18n', function () { render(); });
  Nova.ready().then(function () { render(); reportHeight(); call('ui.ready'); });
})();
