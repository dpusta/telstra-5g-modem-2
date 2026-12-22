'use strict';
'require form';
'require network';

[['MODEM_DATA_NOT_READY', _('The modem data could not be copied and checked, so the modem is off')], ['MODEM_NOT_READY', _('The modem did not start')],
 ['PROTECTED_DATA_CHANGED', _('Protected modem data changed, so the modem was turned off. Restart the router.')], ['RADIO_NOT_ON', _('The mobile radio did not turn on')],
 ['NO_SIM', _('No SIM card')], ['SIM_LOCKED', _('The SIM card needs a PIN or PUK')], ['SIM_NOT_READY', _('The SIM card is not ready')],
 ['NO_NETWORK', _('No mobile network')], ['ROAMING_NOT_ALLOWED', _('Roaming is turned off')], ['CONNECTION_REFUSED', _('The network refused the connection')],
 ['BAD_PROFILE', _('Invalid IP type or APN credentials')], ['ATTACH_FAILED', _('Could not configure the mobile network profile')],
 ['BAD_APN', _('The APN is not valid')], ['BAD_INTERFACE', _('Unexpected answer from the modem')], ['NO_IPV4', _('No IPv4 address received')]
].forEach(function(e) { network.registerErrorCode(e[0], e[1]); });

return network.registerProtocol('telstra', {
	getI18n: function() { return _('Mobile internet (built-in modem)'); },
	getIfname: function() { return this._ubus('l3_device') || 'ccmni'; },
	getPackageName: function() { return null; },
	isFloating: function() { return true; },
	isVirtual: function() { return true; },
	getDevices: function() { return null; },
	containsDevice: function(ifname) { return (network.getIfnameOf(ifname) == this.getIfname()); },
	renderFormOptions: function(s) {
		var o = s.taboption('general', form.Value, 'apn', _('APN'));
		o.placeholder = 'internet';
		o.validate = function(section_id, value) { return (!value || /^[A-Za-z0-9._-]{1,63}$/.test(value)) ? true : _('Invalid APN'); };
		o = s.taboption('general', form.ListValue, 'pdptype', _('IP type'));
		o.value('ipv4v6', _('IPv4 and IPv6'));
		o.value('ipv4', _('IPv4 only'));
		o.value('ipv6', _('IPv6 only'));
		o.default = 'ipv4v6';
		o = s.taboption('general', form.Value, 'probe_target', _('Additional mobile probe IP'),
			_('Optional IPv4 or IPv6 address to ping on the mobile link if the standard probes fail.'));
		o.datatype = 'ipaddr("nomask")';
		o = s.taboption('general', form.ListValue, 'auth', _('Authentication'));
		o.value('none', _('None'));
		o.value('pap', 'PAP');
		o.value('chap', 'CHAP');
		o.default = 'none';
		['username', 'password'].forEach(function(key) {
			var field = s.taboption('general', form.Value, key, key === 'password' ? _('Password') : _('Username'));
			field.depends('auth', 'pap');
			field.depends('auth', 'chap');
			field.password = key === 'password';
			field.rmempty = false;
			field.validate = function(section, value) {
				return /^[ -~]{1,63}$/.test(value) || _('Use 1 to 63 printable ASCII characters');
			};
		});
		o = s.taboption('general', form.Flag, 'roaming', _('Allow roaming'));
		o.default = '0';
	}
});
