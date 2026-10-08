const MINUTE = 60_000;
const numberFormatter = new Intl.NumberFormat('fr-FR');
const validDate = value => typeof value === 'string' && Number.isFinite(Date.parse(value)) ? new Date(value) : null;

export function formatCount(value) {
  return Number.isSafeInteger(value) && value >= 0 ? numberFormatter.format(value) : '—';
}

export function formatDateTime(value, options = {}) {
  const date = validDate(value);
  return date ? new Intl.DateTimeFormat('fr-FR', {
    day: '2-digit', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit', ...options,
  }).format(date) : 'Non renseignée';
}

export function formatServiceDate(value) {
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return null;
  const date = new Date(`${value}T12:00:00Z`);
  if (!Number.isFinite(date.getTime()) || date.toISOString().slice(0, 10) !== value) return null;
  return new Intl.DateTimeFormat('fr-FR', { day: '2-digit', month: 'short', year: 'numeric', timeZone: 'UTC' }).format(date);
}

export function safeLogoUrl(value) {
  return typeof value === 'string' && /^\/status\/logos\/[a-f0-9]{64}\.(?:png|jpg|webp|gif|svg)$/.test(value) ? value : null;
}

export function updateCadence(network) {
  if (!network.automaticUpdates) return 'Mises à jour automatiques désactivées';
  const minutes = network.intervalMinutes;
  if (!Number.isFinite(minutes) || minutes <= 0) return 'Mises à jour automatiques';
  if (minutes % 60 === 0) return `Vérification toutes les ${numberFormatter.format(minutes / 60)} h`;
  return `Vérification toutes les ${numberFormatter.format(minutes)} min`;
}

export function networkState(network) {
  if (network.availability === 'disabled') return { label: 'Réseau désactivé', tone: 'neutral', attention: false };
  if (network.import?.status === 'running') return { label: 'Mise à jour en cours', tone: 'info', attention: false };
  if (network.import?.status === 'queued') return { label: 'Mise à jour en attente', tone: 'info', attention: false };
  if (network.import?.status === 'failed' || network.lastCheckStatus === 'failed') {
    return { label: 'Mise à jour échouée', tone: network.availability === 'available' ? 'warning' : 'bad', attention: true };
  }
  if (network.availability === 'pending') return { label: 'Premier import attendu', tone: 'neutral', attention: false };
  if (network.availability !== 'available') return { label: 'Données indisponibles', tone: 'bad', attention: true };
  if (network.coverage === 'expired') return { label: 'Période d’horaires terminée', tone: 'warning', attention: true };
  if (network.coverage === 'upcoming') return { label: 'Horaires à venir', tone: 'info', attention: false };
  return { label: 'Données disponibles', tone: 'good', attention: false };
}

export function matchesNetwork(network, search, filter) {
  const normalize = text => String(text ?? '').normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLocaleLowerCase('fr-FR');
  if (!normalize(`${network.name ?? ''} ${network.networkId ?? ''}`).includes(normalize(search.trim()))) return false;
  if (filter === 'available') return network.availability === 'available';
  if (filter === 'attention') return networkState(network).attention;
  return true;
}

export function importProgress(job) {
  const stages = { download: 'Téléchargement de la source', import: 'Import des horaires', validate: 'Validation des données', upload: 'Enregistrement des données', publish: 'Publication des horaires' };
  if (job?.status === 'queued') return { label: 'En attente du prochain créneau d’import', percent: null };
  const percent = ['download', 'import'].includes(job?.stage) && typeof job?.percent === 'number' && Number.isFinite(job.percent)
    ? Math.max(0, Math.min(100, Math.round(job.percent))) : null;
  return { label: stages[job?.stage] ?? 'Préparation de la mise à jour', percent };
}

/** A single request at a time, with no timer or request left running on a hidden page. */
export function createStatusRefresher({
  read, onData, onError, onBusy = () => {}, isVisible = () => true,
  now = Date.now, setTimer = setTimeout, clearTimer = clearTimeout,
  intervalMs = MINUTE, timeoutMs = 12_000,
}) {
  let timer = null, pending = null, controller = null, stopped = true, lastAttempt = null;
  const clearScheduled = () => { if (timer !== null) clearTimer(timer); timer = null; };
  const schedule = () => {
    clearScheduled();
    if (stopped || !isVisible()) return;
    timer = setTimer(() => { timer = null; refresh(); }, Math.max(0, intervalMs - (now() - (lastAttempt ?? now()))));
  };
  function refresh(manual = false) {
    if (stopped || !isVisible()) return Promise.resolve();
    if (pending) return pending;
    clearScheduled();
    lastAttempt = now();
    controller = new AbortController();
    const requestController = controller;
    let timedOut = false;
    const timeout = setTimer(() => { timedOut = true; requestController.abort(); }, timeoutMs);
    onBusy(true);
    pending = Promise.resolve().then(() => read(requestController.signal)).then(data => {
      if (!requestController.signal.aborted) onData(data, { manual });
    }).catch(error => {
      if (!requestController.signal.aborted || timedOut) onError(error, { manual });
    }).finally(() => {
      clearTimer(timeout);
      pending = null;
      controller = null;
      onBusy(false);
      schedule();
    });
    return pending;
  }
  return {
    start() { stopped = false; return refresh(); },
    refresh,
    visibilityChanged() {
      clearScheduled();
      if (!isVisible()) { controller?.abort(); return; }
      if (stopped) return;
      if (pending) {
        // An aborted hidden-page request must settle before another can start.
        if (controller?.signal.aborted) return pending.then(() => { if (!stopped && isVisible()) return refresh(); });
        return pending;
      }
      if (lastAttempt === null || now() - lastAttempt >= intervalMs) return refresh();
      schedule();
    },
    stop() { stopped = true; clearScheduled(); controller?.abort(); },
  };
}

export function validateStatus(value) {
  if (!value || value.schemaVersion !== 1 || !validDate(value.generatedAt)
    || !['operational', 'updating', 'degraded', 'unavailable'].includes(value.status)
    || !Array.isArray(value.networks) || value.networks.length > 10_000
    || value.networks.some(network => !network || typeof network.networkId !== 'string' || typeof network.name !== 'string')) {
    throw new Error('Invalid public status response');
  }
  return value;
}

function mountDashboard(document) {
  const get = id => document.getElementById(id);
  const element = (tag, className, text) => {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  };
  let lastData = null, lastReadAt = null;
  const grid = get('network-grid');

  function renderNetwork(network) {
    const state = networkState(network);
    const card = element('article', 'network-card');
    const header = element('div', 'card-header');
    const logo = element('div', 'network-logo');
    logo.setAttribute('aria-hidden', 'true');
    const fallback = () => logo.replaceChildren(element('span', '', (network.name.trim() || network.networkId).slice(0, 3).toLocaleUpperCase('fr-FR')));
    fallback();
    const logoUrl = safeLogoUrl(network.logoUrl);
    if (logoUrl) {
      const image = element('img');
      image.alt = '';
      image.width = 58;
      image.height = 58;
      image.loading = 'lazy';
      image.decoding = 'async';
      image.addEventListener('error', fallback, { once: true });
      image.src = logoUrl;
      logo.replaceChildren(image);
    }
    const heading = element('div', 'network-heading');
    heading.append(element('h3', '', network.name || network.networkId), element('p', 'network-id', `Réseau ${network.networkId}`));
    header.append(logo, heading);
    const status = element('div', 'card-status');
    status.append(element('span', `state-tag tone-${state.tone}`, state.label), element('span', 'cadence', updateCadence(network)));
    card.append(header, status);

    if (!['running', 'queued'].includes(network.import?.status) && (network.import?.status === 'failed' || network.lastCheckStatus === 'failed')) {
      const notice = element('div', 'card-notice tone-warning');
      notice.append(element('strong', '', 'La dernière mise à jour n’a pas abouti.'), element('span', '', network.availability === 'available'
        ? 'La version précédente reste disponible dans l’application.' : 'Aucune donnée publiée n’est actuellement disponible pour ce réseau.'));
      if (validDate(network.lastAttemptAt)) notice.append(element('span', '', ` Dernière tentative : ${formatDateTime(network.lastAttemptAt)}.`));
      card.append(notice);
    } else if (['running', 'queued'].includes(network.import?.status)) {
      const progress = importProgress(network.import);
      const notice = element('div', 'card-notice tone-info');
      const progressHeading = element('div', 'progress-heading');
      progressHeading.append(element('strong', '', progress.label));
      if (progress.percent !== null) progressHeading.append(element('span', '', `${progress.percent} % de l’étape`));
      notice.append(progressHeading, element('span', '', network.availability === 'available' ? 'Les horaires publiés restent accessibles pendant la mise à jour.' : 'Les horaires seront disponibles après validation et activation du réseau.'));
      if (progress.percent !== null) {
        const meter = element('progress', 'import-progress');
        meter.max = 100;
        meter.value = progress.percent;
        meter.setAttribute('aria-label', `${progress.label} : progression de cette étape`);
        notice.append(meter);
      }
      card.append(notice);
    }

    const counts = element('dl', 'card-counts');
    for (const [key, label] of [['routes', 'Lignes'], ['stops', 'Arrêts'], ['trips', 'Trajets']]) {
      const item = element('div', 'count-item');
      item.append(element('dt', '', label), element('dd', '', formatCount(network.counts?.[key])));
      counts.append(item);
    }
    card.append(counts);
    const dates = element('dl', 'date-list');
    for (const [label, value, className, missing] of [
      ['Dernier import publié', network.lastPublishedAt, '', 'Aucun import publié'],
      ['Dernière vérification réussie', network.lastCheckedAt, '', 'Non renseignée'],
      ['Prochaine vérification', network.nextRunAt, 'next-run', network.automaticUpdates ? 'En attente de planification' : 'Non programmée'],
    ]) {
      const row = element('div', `date-row ${className}`);
      const content = element('dd');
      if (validDate(value)) {
        const time = element('time', '', formatDateTime(value));
        time.dateTime = value;
        content.append(time);
      } else content.textContent = missing;
      row.append(element('dt', '', label), content);
      dates.append(row);
    }
    card.append(dates);
    const coverage = element('div', `coverage${network.coverage === 'expired' ? ' tone-warning' : ''}`);
    const icon = element('span', 'coverage-icon', '▦');
    icon.setAttribute('aria-hidden', 'true');
    const range = element('div');
    const start = formatServiceDate(network.serviceStart), end = formatServiceDate(network.serviceEnd);
    const rangeLabel = start && end ? `Du ${start} au ${end}` : start ? `À partir du ${start}` : end ? `Jusqu’au ${end}` : 'Période non renseignée';
    range.append(element('p', 'coverage-label', 'Période des horaires'), element('p', 'coverage-dates', rangeLabel));
    const coverageLabels = { current: 'Période en cours', upcoming: 'À venir', expired: 'Période terminée', unknown: '' };
    coverage.append(icon, range, element('span', 'coverage-status', coverageLabels[network.coverage] ?? ''));
    card.append(coverage);
    return card;
  }

  function renderList() {
    if (!lastData) return;
    const networks = lastData.networks.filter(network => matchesNetwork(network, get('network-search').value, get('network-filter').value));
    get('list-count').textContent = formatCount(networks.length);
    const fragment = document.createDocumentFragment();
    if (!networks.length) {
      const empty = element('div', 'empty-state');
      empty.append(element('h3', '', lastData.networks.length ? 'Aucun réseau ne correspond' : 'Aucun réseau publié pour le moment'), element('p', '', lastData.networks.length ? 'Essayez un autre nom ou sélectionnez « Tous les états ».' : 'Les réseaux apparaîtront ici dès que leurs données seront disponibles.'));
      fragment.append(empty);
    } else for (const network of networks) fragment.append(renderNetwork(network));
    grid.replaceChildren(fragment);
  }

  function setBanner(tone, symbol, title, description) {
    get('service-banner').className = `service-banner tone-${tone}`;
    get('service-symbol').textContent = symbol;
    get('service-title').textContent = title;
    get('service-description').textContent = description;
  }

  const refresher = createStatusRefresher({
    isVisible: () => document.visibilityState !== 'hidden',
    read: async signal => {
      const response = await fetch('/status.json', { signal, cache: 'no-store', credentials: 'omit', headers: { Accept: 'application/json' } });
      if (!response.ok) throw new Error('Status request failed');
      return validateStatus(await response.json());
    },
    onBusy(busy) {
      get('refresh-button').disabled = busy;
      get('refresh-button').setAttribute('aria-busy', String(busy));
      get('refresh-label').textContent = busy ? 'Actualisation…' : 'Actualiser';
      grid.setAttribute('aria-busy', String(busy));
    },
    onData(data, { manual }) {
      lastData = data;
      lastReadAt = new Date().toISOString();
      get('fetch-notice').hidden = true;
      get('refreshed-at').textContent = `État relevé le ${formatDateTime(data.generatedAt)}`;
      const banners = {
        operational: ['good', '✓', 'Les données des réseaux sont disponibles', 'Les dernières versions publiées sont accessibles dans BusConnect.'],
        updating: ['info', '↻', 'Une mise à jour est en cours', 'Consultez ci-dessous la disponibilité des horaires de chaque réseau.'],
        degraded: ['warning', '!', 'Certains réseaux sont à surveiller', 'Une mise à jour ou une période d’horaires demande votre attention.'],
        unavailable: ['bad', '!', 'Les données ne sont pas disponibles', 'Consultez les informations de chaque réseau ci-dessous.'],
      };
      setBanner(...banners[data.status]);
      get('available-count').textContent = formatCount(data.networks.filter(network => network.availability === 'available').length);
      get('network-total').textContent = `sur ${formatCount(data.networks.length)}`;
      get('automatic-count').textContent = formatCount(data.networks.filter(network => network.automaticUpdates).length);
      const latest = data.networks.map(network => validDate(network.lastCheckedAt)).filter(Boolean).sort((a, b) => b - a)[0];
      get('latest-check').textContent = latest ? new Intl.DateTimeFormat('fr-FR', { hour: '2-digit', minute: '2-digit' }).format(latest) : '—';
      get('latest-check-date').textContent = latest ? new Intl.DateTimeFormat('fr-FR', { day: '2-digit', month: 'long', year: 'numeric' }).format(latest) : 'Aucune vérification réussie renseignée';
      renderList();
      if (manual) get('announcements').textContent = `État actualisé. ${data.networks.length} réseaux affichés.`;
    },
    onError(_error, { manual }) {
      setBanner('warning', '!', 'État non actualisé', 'La disponibilité actuelle des réseaux n’a pas pu être vérifiée.');
      const notice = get('fetch-notice');
      notice.hidden = false;
      notice.textContent = lastData
        ? `Les informations ci-dessous correspondent au dernier état reçu le ${formatDateTime(lastReadAt)} (relevé du ${formatDateTime(lastData.generatedAt)}). Une nouvelle tentative aura lieu automatiquement lorsque cette page est visible.`
        : 'Impossible de récupérer les informations pour le moment. Réessayez avec le bouton Actualiser.';
      get('refreshed-at').textContent = lastData ? `Dernière lecture le ${formatDateTime(lastReadAt)}` : 'Dernière tentative sans réponse';
      if (!lastData) {
        const empty = element('div', 'empty-state');
        empty.append(element('h3', '', 'L’état des réseaux est momentanément inaccessible'), element('p', '', 'Cela ne permet pas de conclure à une interruption des horaires dans l’application.'));
        grid.replaceChildren(empty);
      }
      if (manual) get('announcements').textContent = 'L’état n’a pas pu être actualisé. Les informations affichées peuvent être anciennes.';
    },
  });
  get('refresh-button').addEventListener('click', () => refresher.refresh(true));
  get('network-search').addEventListener('input', renderList);
  get('network-filter').addEventListener('change', renderList);
  document.addEventListener('visibilitychange', () => refresher.visibilityChanged());
  globalThis.addEventListener('pagehide', () => refresher.stop());
  globalThis.addEventListener('pageshow', event => { if (event.persisted) refresher.start(); });
  refresher.start();
}

if (typeof document !== 'undefined') mountDashboard(document);
