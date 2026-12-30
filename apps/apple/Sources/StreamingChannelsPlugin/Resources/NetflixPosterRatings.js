// Scena's isolated WebKit world. Only poster identifiers and titles cross the bridge.
(() => {
  'use strict';
  const origins = ['https://www.netflix.com', 'https://netflix.com'];
  if (window !== window.top || !origins.includes(location.origin)) return;
  if (window.__scenaNetflixPosterRatings) {
    window.__scenaNetflixPosterRatings.setEnabled(true);
    return;
  }
  if (!window.webkit?.messageHandlers?.scenaNetflixPosterRatings) return;

  const cards = '.title-card, .title-card-container, [data-uia="title-card-container"], ' +
    '[data-uia="standard-card"], [data-uia="progress-card"], [data-uia="ranked-card"], [data-uia="episodic-card"]';
  const links = 'a[href*="/watch/"], a[href*="/title/"], a[href*="jbv="]';
  const surfaces = cards + ', ' + links;
  const idAttributes = ['data-title-id', 'data-video-id', 'data-videoid'];
  const idSelector = idAttributes.map(name => '[' + name + ']').join(',');
  const validID = value => /^\d{1,20}$/.test(value);
  const badgeClass = 'scena-netflix-poster-rating';
  const records = new Map(), results = new Map(), pending = new Set();
  let enabled = false, browsing = false, generation = 0, timer, routeTimer;

  function query(card) {
    // A title-card-container can carry the ID while its inner card or link carries the title.
    const inner = card.querySelector(cards);
    const link = card.matches(links) ? card : card.querySelector(links) || card.closest(links);
    // Some carousel layouts use only an image link. Ignore text navigation and Play controls.
    if (!inner && !card.matches(cards)) {
      const rect = card.getBoundingClientRect();
      if (rect.width < 100 || rect.height < 60 || !card.querySelector('img, .boxart-container')) return null;
    }
    let id;
    for (const node of [card, inner, link, card.querySelector(idSelector)]) {
      id = idAttributes.map(name => node?.getAttribute(name)).find(validID);
      if (id) break;
    }
    if (link) {
      try {
        const url = new URL(link.getAttribute('href'), location.href);
        if (!origins.includes(url.origin) || url.username || url.password) return null;
        id ||= url.pathname.match(/^\/(?:watch|title)\/(\d+)(?:\/|$)/)?.[1] || url.searchParams.get('jbv');
      } catch { return null; }
    }
    if (!id) {
      const ancestor = card.parentElement?.closest(idSelector);
      id = idAttributes.map(name => ancestor?.getAttribute(name)).find(validID);
    }
    if (!validID(id) && (link || id)) return null;
    const title = (inner?.getAttribute('aria-label') || card.getAttribute('aria-label') ||
      link?.getAttribute('aria-label') || card.querySelector('a[aria-label]')?.getAttribute('aria-label') ||
      card.querySelector('.fallback-text, .boxart-text')?.textContent ||
      card.querySelector('img[alt]:not([alt=""])')?.alt || '').trim();
    if (!title || title.length > 256) return null;
    // Semantic cards can lack an ID. Never turn a carousel position into a Netflix ID.
    const q = { id: id || '', title };
    const type = inner?.dataset.type || card.dataset.type || link?.dataset.type;
    const year = inner?.dataset.year || card.dataset.year || link?.dataset.year;
    if ((inner || card).dataset.uia === 'episodic-card') q.type = 'tv';
    else {
      if (type === 'movie' || type === 'tv') q.type = type;
      if (/^(?:19|20)\d{2}$/.test(year)) q.year = Number(year);
    }
    return q;
  }

  function clear(record) {
    record.badge?.remove();
    if (record.position !== undefined && record.host.style.position === 'relative') {
      record.host.style.position = record.position;
    }
    if (record.addedTitle && record.host.title === record.addedTitle) record.host.removeAttribute('title');
    record.badge = record.position = record.addedTitle = undefined;
  }

  function votes(count) {
    const unit = count >= 999950 ? 1e6 : count >= 1000 ? 1e3 : 1;
    if (unit === 1) return String(count);
    return Number((count / unit).toFixed(1)) + (unit === 1e6 ? 'M' : 'K');
  }

  function render(record, result) {
    const host = record.host;
    const badge = document.createElement('span');
    badge.className = badgeClass;
    badge.dataset.verified = String(result.verified);
    badge.setAttribute('role', 'img');
    badge.setAttribute('aria-label', result.label);
    badge.title = result.label;
    // When the link sits beside the artwork, let clicks through and put the tooltip on the artwork.
    const insideLink = host.closest('a[href]');
    if (!insideLink && !host.hasAttribute('title')) {
      record.addedTitle = host.title = result.label;
    }
    badge.style.cssText = `
      position:absolute; right:0; top:0; z-index:3; display:inline-flex; align-items:center;
      gap:4px; padding:4px 6px; border-radius:0 0 0 7px; white-space:nowrap;
      background:${result.verified ? '#d80d1c' : 'rgba(34,18,23,.94)'}; color:white;
      box-shadow:0 1px 4px #0004, inset 0 0 0 1px ${result.verified ? '#ffffff15' : '#ffffff75'};
      font:700 clamp(11px, 1vw, 14px)/1.1 -apple-system, sans-serif; font-variant-numeric:tabular-nums;
      pointer-events:${insideLink ? 'auto' : 'none'};`;
    const count = document.createElement('span');
    count.style.cssText = 'font-size:.85em; font-weight:500';
    count.textContent = '(' + votes(result.votes) + ')';
    const shield = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    shield.setAttribute('viewBox', '0 0 16 16');
    shield.style.cssText = 'width:1em; height:1em';
    const path = document.createElementNS(shield.namespaceURI, 'path');
    path.setAttribute('stroke', 'currentColor');
    path.setAttribute('stroke-width', '1.5');
    path.setAttribute('stroke-linecap', 'round');
    path.setAttribute('fill', 'none');
    path.setAttribute('d', 'M8 1L14 3.5V7Q14 11.5 8 15Q2 11.5 2 7V3.5Z ' +
      (result.verified ? 'M5.2 7.6L7.2 9.6L11 5.7' : 'M6.5 6A1.5 1.5 0 1 1 9 7.2Q8 7.8 8 8.6M8 11v.1'));
    shield.append(path);
    badge.append(result.score.toFixed(1) + ' ', count, shield);
    if (getComputedStyle(host).position === 'static') {
      record.position = host.style.position;
      host.style.position = 'relative';
    }
    host.append(badge);
    record.badge = badge;
  }

  async function lookup(key, q, epoch) {
    pending.add(key);
    let result;
    try { result = await window.webkit.messageHandlers.scenaNetflixPosterRatings.postMessage(q); } catch { /* No badge on lookup failure. */ }
    if (epoch !== generation) return;
    pending.delete(key);
    if (results.size >= 512) results.delete(results.keys().next().value);
    if (!Number.isFinite(result?.score) || !Number.isInteger(result.votes)) result = null;
    results.set(key, { result, expires: Date.now() + (result ? 3600000 : 300000) });
    schedule();
  }

  // Re-read identity before displaying a reply. Netflix recycles existing nodes as rows scroll.
  function update() {
    timer = undefined;
    syncRoute();
    for (const [card, record] of records) {
      if (!card.isConnected || !card.matches(surfaces) || card.parentElement?.closest(surfaces)) {
        intersections.unobserve(card);
        records.delete(card);
        clear(record);
        continue;
      }
      if (!record.near || !record.dirty) continue;
      const q = query(card);
      const key = JSON.stringify(q);
      const host = card.querySelector('.boxart-container') || card.querySelector(cards) || card;
      record.dirty = false;
      if (record.key === key && record.badge?.parentNode === host) continue;
      clear(record);
      record.host = host;
      record.key = key;
      if (!q) continue;
      const cached = results.get(key);
      if (cached && cached.expires > Date.now()) {
        if (cached.result) render(record, cached.result);
      } else {
        record.dirty = true;
        if (pending.size < 3 && !pending.has(key)) lookup(key, q, generation);
      }
    }
  }

  function schedule() {
    if (browsing && timer === undefined) timer = setTimeout(update, 40);
  }

  const intersections = new IntersectionObserver(entries => {
    for (const entry of entries) {
      const record = records.get(entry.target);
      if (!record) continue;
      record.near = entry.isIntersecting;
      record.dirty = true;
      if (!record.near) clear(record);
    }
    schedule();
  }, { rootMargin: '180px 240px' });

  function discover(root) {
    function track(card) {
      if (records.has(card) || card.parentElement?.closest(surfaces) || card.closest('.previewModal--wrapper')) return;
      records.set(card, {});
      intersections.observe(card);
    }
    if (root.matches?.(surfaces)) track(root);
    root.querySelectorAll(surfaces).forEach(track);
  }

  // Inspect just the inserted subtrees and their owning cards, not every poster on every mutation.
  const mutations = new MutationObserver(changes => {
    for (const change of changes) {
      if (change.addedNodes.length === 1 && change.addedNodes[0].classList?.contains(badgeClass)) continue;
      for (const node of change.addedNodes) if (node.nodeType === 1) discover(node);
      const target = change.target.nodeType === 1 ? change.target : change.target.parentElement;
      if (['class', 'data-uia', 'href'].includes(change.attributeName)) {
        if (records.has(target) !== target.matches(surfaces)) {
          discover(target);
          schedule();
        }
      }
      if (idAttributes.includes(change.attributeName)) {
        for (const node of target.querySelectorAll(surfaces)) {
          const child = records.get(node);
          if (child) child.dirty = true;
        }
        schedule();
      }
      let owner = target?.closest(surfaces);
      while (owner && !records.has(owner)) owner = owner.parentElement?.closest(surfaces);
      if (owner) records.get(owner).dirty = true;
      if (owner || change.removedNodes.length) schedule();
    }
    syncRoute();
  });

  function stop() {
    browsing = false;
    generation++;
    clearTimeout(timer);
    timer = undefined;
    mutations.disconnect();
    intersections.disconnect();
    for (const record of records.values()) clear(record);
    records.clear();
    pending.clear();
    results.clear();
  }

  function syncRoute() {
    const active = enabled && /^\/(?:browse|search|latest|kids|genre|title)(?:\/|$)/.test(location.pathname);
    if (active === browsing) return;
    if (!active) return stop();
    browsing = true;
    mutations.observe(document, {
      childList: true, subtree: true, characterData: true, attributes: true,
      attributeFilter: ['href', 'alt', 'aria-label', 'class', 'data-uia', 'data-type', 'data-year', ...idAttributes]
    });
    discover(document);
  }

  function setEnabled(value) {
    if (enabled === value) return;
    enabled = value;
    if (enabled) {
      window.addEventListener('popstate', syncRoute);
      window.addEventListener('pageshow', syncRoute);
      window.addEventListener('pagehide', stop);
      // Also catch pushState from Netflix's page world without wrapping its history functions.
      routeTimer = setInterval(syncRoute, 750);
      syncRoute();
    } else {
      window.removeEventListener('popstate', syncRoute);
      window.removeEventListener('pageshow', syncRoute);
      window.removeEventListener('pagehide', stop);
      clearInterval(routeTimer);
      stop();
    }
  }

  window.__scenaNetflixPosterRatings = {
    setEnabled,
    refresh() { stop(); syncRoute(); },
    dispose() { setEnabled(false); delete window.__scenaNetflixPosterRatings; }
  };
  setEnabled(true);
})();
