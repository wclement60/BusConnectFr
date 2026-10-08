'use strict';

const $ = (id) => document.getElementById(id);
const state = { revision: 0, resultToken: 0, detailToken: 0, stops: [], routes: new Map(), selected: null, manifest: null, ready: false, search: null, offset: 0 };
const fold = (value) => String(value ?? '').normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();
const isoDate = (value) => /^\d{8}$/.test(value ?? '') ? `${value.slice(0, 4)}-${value.slice(4, 6)}-${value.slice(6, 8)}` : value;
const longDate = (value) => new Intl.DateTimeFormat('fr-FR', { day: 'numeric', month: 'long', year: 'numeric', timeZone: 'Europe/Paris' }).format(new Date(`${value}T12:00:00Z`));
const parisToday = () => {
  const parts = Object.fromEntries(new Intl.DateTimeFormat('en-GB', { timeZone: 'Europe/Paris', year: 'numeric', month: '2-digit', day: '2-digit' }).formatToParts(new Date()).map((part) => [part.type, part.value]));
  return `${parts.year}-${parts.month}-${parts.day}`;
};
function text(tag, value, className) {
  const element = document.createElement(tag);
  element.textContent = value;
  if (className) element.className = className;
  return element;
}
function errorAt(id, message = '') { $(id).textContent = message; $(id).hidden = !message; }
function stopMeta(stop) {
  const kind = ({ 1: 'Station', 2: 'Entrée', 3: 'Accès', 4: 'Zone d’embarquement' })[stop.location_type] ?? 'Arrêt / quai';
  return [kind, stop.platform_code ? `quai ${stop.platform_code}` : '', `ID ${stop.stop_id}`, stop.stop_code && stop.stop_code !== stop.stop_id ? `code ${stop.stop_code}` : ''].filter(Boolean).join(' · ');
}
function displayClock(value) {
  if (!value) return { label: '—', offset: '' };
  const parts = value.split(':');
  const hours = Number(parts[0]);
  const days = Math.floor(hours / 24);
  return { label: `${String(hours % 24).padStart(2, '0')}:${parts[1]}`, offset: days ? `+${days} jour${days > 1 ? 's' : ''}` : '' };
}
async function json(url, signal) {
  const response = await fetch(url, { signal, cache: 'no-store' });
  if (!response.ok) throw new Error(response.status === 404 ? 'Ces données ne sont plus disponibles. Rechargez les données pour réessayer.' : 'Impossible de charger les données. Vérifiez votre connexion, puis réessayez.');
  return response.json();
}
async function resource(name, parameters, context, signal) {
  const query = new URLSearchParams({ ...parameters, version: context.version });
  const result = await json(`/v1/networks/${encodeURIComponent(context.networkId)}/${name}?${query}`, signal);
  if (result.version !== context.version) throw new Error('La version des données ne correspond pas. Rechargez les données.');
  return result;
}
async function catalogue(name, context, signal) {
  const items = [];
  for (let offset = 0; ; offset += 1000) {
    const page = await resource(name, { limit: '1000', offset: String(offset) }, context, signal);
    if (!Array.isArray(page.items)) throw new Error('Le catalogue reçu est invalide.');
    items.push(...page.items);
    if (!page.hasMore) return items;
    if (!page.items.length) throw new Error('Le chargement du catalogue a été interrompu.');
  }
}
function closeDetail(restoreFocus = false) {
  state.detailController?.abort();
  state.detailToken++;
  $('trip-panel').hidden = true;
  $('trip-stops').replaceChildren();
  if (restoreFocus && state.detailOpener?.isConnected) state.detailOpener.focus();
}
function clearResults(message = 'Choisissez un arrêt et une date pour consulter les horaires.') {
  state.departureController?.abort();
  state.resultToken++;
  state.search = null;
  state.offset = 0;
  $('departures').replaceChildren();
  $('more').hidden = true;
  $('departure-count').hidden = true;
  $('departures-status').textContent = message;
  $('departures-status').className = 'empty-state';
  $('departures-status').hidden = false;
  $('search-summary').textContent = '';
  errorAt('departures-error');
  $('search-submit').disabled = !state.ready;
  $('search-submit').textContent = 'Afficher les départs';
  closeDetail();
}
function selectStop(stop, focusDate = false) {
  state.selected = stop;
  $('stop-search').value = stop.stop_name || stop.stop_id;
  $('selected-name').textContent = stop.stop_name || stop.stop_id;
  $('selected-meta').textContent = stopMeta(stop);
  $('selected-stop').hidden = false;
  $('station-help').hidden = Number(stop.location_type) !== 1;
  errorAt('form-error');
  clearResults('L’arrêt est choisi. Lancez la recherche pour afficher ses départs.');
  renderStopOptions();
  if (focusDate) $('service-date').focus();
}
function renderStopOptions() {
  const query = fold($('stop-search').value.trim());
  $('stop-options').replaceChildren();
  if (!query || !state.ready) { $('stop-result-count').textContent = ''; return; }
  const terms = query.split(/\s+/);
  const matches = state.stops.filter((stop) => terms.every((term) => stop.searchKey.includes(term)));
  $('stop-result-count').textContent = matches.length ? `${matches.length} arrêt${matches.length > 1 ? 's' : ''} ou quai${matches.length > 1 ? 's' : ''}${matches.length > 20 ? ' · 20 affichés, précisez votre recherche' : ''}.` : 'Aucun arrêt correspondant. Essayez un autre nom ou un identifiant.';
  const fragment = document.createDocumentFragment();
  for (const stop of matches.slice(0, 20)) {
    const item = document.createElement('li');
    const button = text('button', '', 'stop-option');
    button.type = 'button';
    button.setAttribute('aria-pressed', String(state.selected?.stop_id === stop.stop_id));
    button.append(text('strong', stop.stop_name || stop.stop_id), text('span', stopMeta(stop)));
    button.addEventListener('click', () => selectStop(stop, true));
    item.append(button); fragment.append(item);
  }
  $('stop-options').append(fragment);
}
async function load() {
  const revision = ++state.revision;
  state.loadController?.abort();
  const controller = new AbortController();
  state.loadController = controller;
  state.ready = false;
  state.selected = null;
  state.manifest = null;
  state.stops = [];
  state.routes = new Map();
  clearResults();
  errorAt('load-error'); errorAt('form-error');
  for (const id of ['stop-search', 'service-date', 'departure-time', 'example', 'search-submit']) $(id).disabled = true;
  $('selected-stop').hidden = true;
  $('stop-options').replaceChildren();
  $('stop-result-count').textContent = '';
  $('catalogue-status').textContent = 'Chargement du catalogue…';
  $('coverage').textContent = 'Lecture des données…';
  $('data-version').textContent = '—';
  $('data-generated').textContent = '—';
  $('reload').textContent = 'Recharger les données';
  try {
    const config = await json('/demo-config', controller.signal);
    if (!config.networkId || typeof config.networkId !== 'string') throw new Error('Le réseau de test n’est pas configuré.');
    const manifest = await json(`/v1/networks/${encodeURIComponent(config.networkId)}/manifest`, controller.signal);
    if (!/^[a-f0-9]{64}$/.test(manifest.version) || manifest.networkId !== config.networkId) throw new Error('La version reçue est invalide.');
    const [stops, routes] = await Promise.all([catalogue('stops', manifest, controller.signal), catalogue('routes', manifest, controller.signal)]);
    if (revision !== state.revision) return;
    state.manifest = manifest;
    state.stops = stops.map((stop) => ({ ...stop, searchKey: fold([stop.stop_name, stop.stop_id, stop.stop_code, stop.platform_code].filter(Boolean).join(' ')) }));
    state.routes = new Map(routes.map((route) => [route.route_id, route]));
    state.ready = true;
    $('network-name').textContent = `du réseau ${config.networkId}`;
    const start = isoDate(manifest.serviceStart), end = isoDate(manifest.serviceEnd), today = parisToday();
    $('service-date').min = start;
    $('service-date').max = end;
    $('service-date').value = today < start ? start : today > end ? end : today;
    $('coverage').textContent = `Données du ${longDate(start)} au ${longDate(end)}.`;
    $('catalogue-status').textContent = `${stops.length.toLocaleString('fr-FR')} arrêts / quais · ${routes.length.toLocaleString('fr-FR')} lignes`;
    $('data-version').textContent = manifest.version;
    $('data-generated').textContent = new Intl.DateTimeFormat('fr-FR', { dateStyle: 'long', timeStyle: 'short', timeZone: 'Europe/Paris' }).format(new Date(manifest.generatedAt));
    for (const id of ['stop-search', 'service-date', 'departure-time', 'search-submit']) $(id).disabled = false;
    state.example = state.stops.find((stop) => stop.stop_id === '7-1090') ?? state.stops.find((stop) => fold(stop.stop_name).includes('republique') && Number(stop.location_type ?? 0) === 0);
    $('example').hidden = !state.example;
    $('example').disabled = !state.example;
    renderStopOptions();
  } catch (error) {
    if (controller.signal.aborted || revision !== state.revision) return;
    controller.abort();
    $('catalogue-status').textContent = 'Catalogue indisponible.';
    $('coverage').textContent = 'Les données n’ont pas pu être chargées.';
    errorAt('load-error', error.message);
  }
}
function startSearch(event) {
  event.preventDefault();
  if (!state.ready) return;
  errorAt('form-error');
  if (!state.selected) { errorAt('form-error', 'Choisissez un arrêt ou un quai dans les résultats de recherche.'); $('stop-search').focus(); return; }
  const match = /^(\d{1,3}):([0-5]\d)(?::([0-5]\d))?$/.exec($('departure-time').value.trim());
  if (!match || Number(match[1]) > 167) { errorAt('form-error', 'Saisissez une heure valide, par exemple 08:00 ou 25:10 (maximum 167:59).'); $('departure-time').focus(); return; }
  if (!$('service-date').checkValidity()) { $('service-date').reportValidity(); return; }
  clearResults('Recherche des départs…');
  state.search = { ...state.manifest, stop: state.selected, date: $('service-date').value, from: `${match[1].padStart(2, '0')}:${match[2]}:${match[3] ?? '00'}` };
  $('search-summary').textContent = `${state.selected.stop_name || state.selected.stop_id} · ${longDate(state.search.date)} · dès ${match[1].padStart(2, '0')}:${match[2]}`;
  void loadDepartures();
}
async function loadDepartures() {
  const search = state.search;
  if (!search) return;
  state.departureController?.abort();
  const controller = new AbortController();
  state.departureController = controller;
  const token = ++state.resultToken;
  $('search-submit').disabled = true;
  $('search-submit').textContent = 'Recherche…';
  $('more').disabled = true;
  errorAt('departures-error');
  try {
    const page = await resource('departures', { stop_id: search.stop.stop_id, service_date: search.date, from: search.from, limit: '50', offset: String(state.offset) }, search, controller.signal);
    if (token !== state.resultToken || search !== state.search) return;
    for (const departure of page.items) {
      const row = text('li', '', 'departure');
      const info = document.createElement('div');
      const route = state.routes.get(departure.route_id);
      const line = departure.route_short_name || route?.route_short_name || departure.route_id;
      const direction = departure.trip_headsign || departure.route_long_name || route?.route_long_name || 'Destination non renseignée';
      const detail = text('button', 'Voir les arrêts', 'text-button');
      detail.type = 'button';
      const time = displayClock(departure.departure_time);
      detail.setAttribute('aria-label', `Voir les arrêts de la ligne ${line}, vers ${direction}, à ${time.label}${time.offset ? `, ${time.offset}` : ''}`);
      detail.addEventListener('click', () => void loadTrip(departure, search, detail));
      info.append(text('p', direction, 'departure-direction'), detail);
      const hour = text('div', '', 'departure-time');
      hour.append(text('strong', time.label));
      if (time.offset) hour.append(text('span', time.offset, 'day-offset'));
      row.append(text('span', line, 'route-badge'), info, hour);
      $('departures').append(row);
    }
    state.offset += page.items.length;
    $('departures-status').hidden = false;
    $('departures-status').className = state.offset > 0 ? 'sr-only' : 'empty-state';
    $('departures-status').textContent = state.offset ? `${state.offset} départs affichés.` : 'Aucun départ trouvé à partir de cette heure pour ce jour de service. Essayez une autre heure, un autre jour ou un autre quai.';
    $('departure-count').textContent = `${state.offset}${page.hasMore ? '+' : ''}`;
    $('departure-count').hidden = state.offset === 0;
    $('more').hidden = !page.hasMore;
  } catch (error) {
    if (controller.signal.aborted || token !== state.resultToken) return;
    errorAt('departures-error', error.message);
    $('departures-status').hidden = true;
  } finally {
    if (token === state.resultToken) { $('search-submit').disabled = !state.ready; $('search-submit').textContent = 'Afficher les départs'; $('more').disabled = false; }
  }
}
async function loadTrip(departure, search, opener) {
  closeDetail();
  const token = ++state.detailToken;
  const controller = new AbortController();
  state.detailController = controller;
  state.detailOpener = opener;
  const route = state.routes.get(departure.route_id);
  const line = departure.route_short_name || route?.route_short_name || departure.route_id;
  $('trip-title').textContent = `Ligne ${line} · ${departure.trip_headsign || route?.route_long_name || 'Parcours'}`;
  $('trip-context').textContent = `${longDate(search.date)} · ${search.stop.stop_name || search.stop.stop_id}`;
  $('trip-status').textContent = 'Chargement des arrêts…';
  $('trip-panel').hidden = false;
  $('trip-panel').focus({ preventScroll: true });
  $('trip-panel').scrollIntoView({ behavior: 'auto', block: 'nearest' });
  try {
    const result = await resource('trip', { trip_id: departure.trip_id }, search, controller.signal);
    if (token !== state.detailToken || search !== state.search) return;
    $('trip-status').textContent = `${result.stopTimes.length} arrêts · les heures après minuit sont indiquées +1 jour.`;
    for (const stop of result.stopTimes) {
      const selected = stop.stop_id === search.stop.stop_id && stop.stop_sequence === departure.stop_sequence;
      const row = text('li', '', `trip-stop${selected ? ' selected' : ''}`);
      const time = displayClock(stop.departure_time || stop.arrival_time);
      const hour = text('div', time.label, 'trip-stop-time');
      if (time.offset) hour.append(text('span', time.offset, 'day-offset'));
      const info = document.createElement('div');
      info.append(text('span', `${stop.stop_name || stop.stop_id}${selected ? ' · votre arrêt' : ''}`, 'trip-stop-name'));
      info.append(text('p', `ID ${stop.stop_id}${!stop.departure_time && !stop.arrival_time ? ' · horaire non renseigné' : ''}`, 'hint'));
      row.append(hour, info);
      $('trip-stops').append(row);
    }
  } catch (error) {
    if (!controller.signal.aborted && token === state.detailToken) $('trip-status').textContent = error.message;
  }
}
$('reload').addEventListener('click', () => void load());
$('stop-search').addEventListener('input', () => { state.selected = null; $('selected-stop').hidden = true; errorAt('form-error'); clearResults(); renderStopOptions(); });
for (const id of ['service-date', 'departure-time']) $(id).addEventListener('input', () => { errorAt('form-error'); clearResults('Les paramètres ont changé. Lancez une nouvelle recherche.'); });
$('example').addEventListener('click', () => { if (state.example && state.ready) selectStop(state.example, true); });
$('search-form').addEventListener('submit', startSearch);
$('more').addEventListener('click', () => void loadDepartures());
$('close-trip').addEventListener('click', () => closeDetail(true));
void load();
