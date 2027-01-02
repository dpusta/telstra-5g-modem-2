'use strict';
'require view';
'require rpc';
'require poll';
'require ui';
'require dom';

var callStatus = rpc.declare({ object: 'telstra-cell', method: 'status' });
var callSetCA = rpc.declare({ object: 'telstra-cell', method: 'set_ca', params: [ 'profile' ] });
var callSetMode = rpc.declare({ object: 'telstra-cell', method: 'set_mode', params: [ 'mode' ] });
var callReconnect = rpc.declare({ object: 'telstra-cell', method: 'reconnect' });
var callBandSteer = rpc.declare({ object: 'telstra-cell', method: 'band_steer', params: [ 'enable' ] });
var callDownloadLimit = rpc.declare({ object: 'telstra-cell', method: 'download_limit', params: [ 'enable' ] });

// Automatic download limit (telstra-autorate): status and the on/off switch
function downloadLimit(a) {
	var on = a.enabled;
	var state = !on ? _('Off: downloads are not limited.')
		: a.state == 'other' ? _('On, but waiting: another download limit (SQM?) is active on the mobile connection.')
		: a.state == 'active' && a.limit ? _('On: the limit is %s Mbit/s right now.').format((a.limit / 1000).toFixed(1))
		: _('On: waiting for the mobile connection.');
	var btn = E('button', { 'class': 'btn ' + (on ? 'cbi-button-reset' : 'cbi-button-apply'), 'click': ui.createHandlerFn(null, function() {
		return callDownloadLimit(!on).then(function(r) {
			ui.addNotification(null, E('p', {}, [ r && r.ok ? (on ? _('The automatic download limit is off.') : _('The automatic download limit is on.')) : _('Could not change the download limit: ') + ((r && r.error) || '') ]), r && r.ok ? 'info' : 'warning');
		});
	}) }, on ? _('Switch off') : _('Switch on'));
	return E('div', {}, [
		E('p', _('A large download fills the queue in the mobile network, and games and calls lag. With the automatic limit the router keeps downloads just below the speed the connection has at the moment, which it finds by measuring the delay 5 times a second. Downloads get a little slower, and a new one can take a while to reach full speed. The measurements use about 1 GB a month.')),
		E('p', {}, [ E('b', {}, [ state ]), ' ', btn ])
	]);
}

// Automatic band selection (telstra-bandsteer): status, recent decisions and the on/off switch
function bandSteer(b) {
	if (!b) return E('p', _('Not available in this build.'));
	var on = b.enabled;
	var state = !on ? _('Off: the modem uses all bands.')
		: b.using == 'all' ? _('On: the modem chooses between all bands right now.')
		: b.using == 'other' ? _('On: using a hand-picked set of bands until a better one is found.')
		: _('On: using %s.').format(b.using || '-');
	var btn = E('button', { 'class': 'btn ' + (on ? 'cbi-button-reset' : 'cbi-button-apply'), 'click': ui.createHandlerFn(null, function() {
		if (!on && !confirm(_('Switch on automatic band selection? The first time, the router looks for the bands available here: no internet for up to 10 minutes. After that, each change of band takes about 20 seconds.'))) return;
		if (on && b.using != 'all' && !confirm(_('Switch off automatic band selection? The router reconnects with all bands (about 30 seconds).'))) return;
		return callBandSteer(!on).then(function(r) {
			ui.addNotification(null, E('p', r && r.ok ? (on ? _('Automatic band selection is off.') : _('Automatic band selection is on.')) : _('Could not change band selection: ') + ((r && r.error) || '')), r && r.ok ? 'info' : 'warning');
		});
	}) }, on ? _('Switch off') : _('Switch on'));
	var out = [
		E('p', _('The modem picks a 4G band by signal strength, which can leave it on a congested one: lag spikes even when nobody else is using the connection. With automatic band selection the router measures the delay of each band here, at different times of the day, and uses the best one. Each change interrupts the connection for about 20 seconds: while it is in use, only when it is really laggy and at most every 20 minutes; with very little traffic, mostly at night (2 to 6, by the time zone set under System), freely. If a band loses the connection for 3 minutes, all bands are used again. A single 4G band can be slower for large downloads, and the measurements use about 300 MB a month.')),
		E('p', {}, [ E('b', state), ' ', btn ])
	];
	if (on && b.scores && b.scores.length) out.push(E('p', {}, [ _('Measured delay (lower is better): ') + b.scores.map(function(c) { return (c.name == 'all' ? _('all bands') : c.name) + ' ' + c.ms + ' ms'; }).join(', ') ]));
	if (b.log && b.log.length) out.push(E('pre', { 'style': 'font-size:90%;white-space:pre-wrap' }, [ b.log.join('\n') ]));	// in a list: shown as text, never as HTML
	return E('div', {}, out);
}

function quality(kind, v) {
	if (v == null) return [ '-', '' ];
	var t = { rsrp: [ -80, -90, -100 ], rsrq: [ -10, -15, -20 ], sinr: [ 20, 13, 0 ] }[kind];
	var q = v >= t[0] ? _('excellent') : v >= t[1] ? _('good') : v >= t[2] ? _('fair') : _('poor');
	var c = v >= t[1] ? '#2e7d32' : v >= t[2] ? '#ef6c00' : '#c62828';
	return [ v + (kind == 'rsrp' ? ' dBm' : ' dB'), E('span', { 'style': 'color:' + c + ';font-weight:bold' }, ' ' + q) ];
}
// Signal strength in percent from RSRP: -125 dBm or worse = 0 %, -75 dBm or better = 100 % (linear).
function pct(rsrp) { return rsrp == null ? null : Math.max(0, Math.min(100, Math.round((rsrp + 125) * 2))); }
function bar(rsrp) {
	var p = pct(rsrp); if (p == null) return '-';
	var c = p >= 70 ? '#2e7d32' : p >= 40 ? '#f9a825' : p >= 20 ? '#ef6c00' : '#c62828';
	return E('div', { 'style': 'display:flex;align-items:center;gap:.6em' }, [
		E('div', { 'style': 'width:12em;height:1em;border:1px solid #888;border-radius:3px;overflow:hidden' }, E('div', { 'style': 'height:100%;width:' + p + '%;background:' + c })),
		E('b', p + ' %') ]);
}
function bytes(n) { var u = [ 'B', 'KB', 'MB', 'GB', 'TB' ], i = 0; n = +n || 0; while (n >= 1000 && i < 4) { n /= 1000; i++; } return n.toFixed(i ? 1 : 0) + ' ' + u[i]; }
function dur(s) { s = +s || 0; var d = Math.floor(s / 86400), h = Math.floor(s % 86400 / 3600), m = Math.floor(s % 3600 / 60); return (d ? d + 'd ' : '') + h + 'h ' + m + 'm'; }
function rows(list) {
	return E('table', { 'class': 'table' }, list.map(function(r) {
		return E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td left', 'width': '33%' }, r[0]), E('td', { 'class': 'td left' }, Array.isArray(r[1]) ? r[1] : (r[1] instanceof Node) ? [ r[1] ] : [ r[1] == null || r[1] === '' ? '-' : String(r[1]) ]) ]);
	}));
}

return view.extend({
	load: function() { return L.resolveDefault(callStatus(), {}); },

	draw: function(s) {
		var n = s.network || {}, l = s.lte || {}, r = s.nr, w = s.wan || {}, t = s.temps || {}, m = s.modem || {};
		var out = [ E('h3', _('Connection')), rows([
			[ _('Status'), w.up ? _('connected') : _('not connected') ],
			[ _('Technology'), E('b', n.tech) ],
			[ _('4G signal'), bar(l.rsrp) ],
			[ _('5G signal'), r ? bar(r.rsrp) : '-' ],
			[ _('Operator'), (n.operator || '') + (n.mccmnc ? ' (' + n.mccmnc + ')' : '') ],
			[ _('Registration'), n.registration ],
			[ _('Network mode'), n.mode_text ],
			[ _('Antennas'), m.antenna == 'external' ? E('b', _('external')) : m.antenna == 'internal' ? E('b', _('internal')) : '-' ],
			[ _('Connected for'), w.up ? dur(w.uptime) : '-' ],
			[ _('IPv4 address'), w.ipv4 ],
			[ _('Data since connect'), _('down') + ' ' + bytes(w.rx_bytes) + ', ' + _('up') + ' ' + bytes(w.tx_bytes) ],
			[ _('SIM'), m.sim ],
			[ _('Modem firmware'), m.firmware ]
		]), E('h3', _('4G (LTE)')), rows([
			[ _('Signal'), bar(l.rsrp) ], [ _('Band'), l.band ], [ _('EARFCN / PCI'), (l.earfcn || '-') + ' / ' + (l.pci || '-') ],
			[ _('RSRP'), quality('rsrp', l.rsrp) ], [ _('RSRQ'), quality('rsrq', l.rsrq) ], [ _('SINR (approx.)'), quality('sinr', l.sinr) ],
			[ _('RSSI'), l.rssi != null ? l.rssi + ' dBm' : '-' ],
			[ _('Carrier aggregation'), l.carriers > 1 ? l.carriers + ' ' + _('carriers') + ': ' + l.bandwidths.join(' + ') + ' MHz = ' + l.total_mhz + ' MHz' : _('no') ]
		]), E('h3', _('5G (NR)')), r ? rows([
			[ _('Signal'), bar(r.rsrp) ], [ _('Band'), r.band ], [ _('NR-ARFCN'), r.arfcn ],
			[ _('RSRP'), quality('rsrp', r.rsrp) ], [ _('RSRQ'), quality('rsrq', r.rsrq) ], [ _('SINR (approx.)'), quality('sinr', r.sinr) ],
			[ _('RSSI'), r.rssi != null ? r.rssi + ' dBm' : '-' ]
		]) : E('p', _('No 5G connection right now (5G NSA is added on top of 4G when the network allows it, usually during data transfer).')) ];
		var cells = s.cells || [];
		out.push(E('h3', _('Other cells seen')));
		out.push(cells.length ? E('table', { 'class': 'table' }, [ E('tr', { 'class': 'tr table-titles' }, [ _('Type'), _('Band'), _('ARFCN'), _('PCI'), _('RSRP'), _('RSRQ') ].map(function(h) { return E('th', { 'class': 'th left' }, h); })) ].concat(cells.map(function(c) {
			return E('tr', { 'class': 'tr' }, [ c.rat, c.band, c.arfcn, c.pci, c.rsrp != null ? c.rsrp + ' dBm' : '-', c.rsrq != null ? c.rsrq + ' dB' : '-' ].map(function(v) { return E('td', { 'class': 'td left' }, String(v == null ? '-' : v)); }));
		}))) : E('p', '-'));
		out.push(E('h3', _('Automatic band selection')));
		if (s.lte_ca)
			out.push(rows([ [ _('Active LTE aggregation profile'), s.lte_ca === 'extended' ? _('Extended') : _('Factory') ] ]));
		out.push(bandSteer(s.bandsteer));
		if (s.autorate) {
			out.push(E('h3', _('Automatic download limit')));
			out.push(downloadLimit(s.autorate));
		}
		out.push(E('h3', _('Temperatures')));
		out.push(rows([ [ _('System chip'), t.soc_max != null ? t.soc_max + ' °C' : '-' ], [ _('Modem'), t.md_rf != null ? t.md_rf + ' °C' : '-' ], [ _('4G amplifier'), t.ltepa_ntc != null ? t.ltepa_ntc + ' °C' : '-' ], [ _('5G amplifier'), t.nrpa_ntc != null ? t.nrpa_ntc + ' °C' : '-' ] ]));
		return E('div', {}, out);
	},

	render: function(s) {
		var self = this, box = E('div', {}, this.draw(s));
		var sel = E('select', { 'class': 'cbi-input-select' }, [ [ 21, _('3G + 4G + 5G (default)') ], [ 19, _('4G + 5G') ], [ 3, _('4G only') ], [ 15, _('5G only (standalone; usually no service here)') ] ].map(function(o) {
			return E('option', { 'value': o[0], 'selected': (s.network && s.network.mode == o[0]) ? '' : null }, o[1]);
		}));
		var ctl = E('div', { 'class': 'cbi-section' }, [ E('h3', _('Settings')),
			E('p', _('Changing the network mode briefly interrupts the connection. If the router loses service, choose the default again here (Wi-Fi and the wired network keep working).')),
			E('div', {}, [ sel, ' ',
				E('button', { 'class': 'btn cbi-button-apply', 'click': ui.createHandlerFn(this, function() {
					return callSetMode(+sel.value).then(function(r) { ui.addNotification(null, E('p', r && r.ok ? _('Network mode changed.') : _('The modem did not confirm the change: ') + ((r && r.error) || '')), r && r.ok ? 'info' : 'warning'); });
				}) }, _('Apply mode')), ' ',
				E('button', { 'class': 'btn cbi-button-action', 'click': ui.createHandlerFn(this, function() {
					return callReconnect().then(function() { ui.addNotification(null, E('p', _('Reconnecting the mobile connection...')), 'info'); });
				}) }, _('Reconnect')) ]) ]);
		if (s && s.lte_ca) {
			var ca = E('select', { 'class': 'cbi-input-select' }, [
				E('option', { value: 'factory' }, _('Factory')),
				E('option', { value: 'extended' }, _('Extended'))
			]);
			ca.value = s.lte_ca;
			ctl.appendChild(E('div', {}, [
				E('h4', _('LTE carrier aggregation')),
				E('p', _('Extended skips the regional combination filter. Changing this setting can briefly interrupt mobile service.')),
				ca, ' ', E('button', { 'class': 'btn cbi-button-apply', 'click': ui.createHandlerFn(this, function() {
					return callSetCA(ca.value).then(function(r) {
						ui.addNotification(null, E('p', r && r.ok ? _('Saved. Check the active profile after reconnection.') :
							_('Could not apply the profile. Check pending network changes.')), r && r.ok ? 'info' : 'warning');
					});
				}) }, _('Apply profile'))
			]));
		}
		poll.add(function() { return L.resolveDefault(callStatus(), null).then(function(n) { if (n) dom.content(box, self.draw(n)); }); }, 10);
		return E('div', {}, [ E('h2', _('Cellular')), E('div', { 'class': 'cbi-map-descr' }, _('Live values from the modem, refreshed every 10 seconds.')), box, ctl ]);
	},
	handleSave: null, handleSaveApply: null, handleReset: null
});
