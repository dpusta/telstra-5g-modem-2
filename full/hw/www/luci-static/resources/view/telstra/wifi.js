'use strict';
'require view';
'require form';

return view.extend({
	render: function() {
		var m = new form.Map('telstra_wifi', _('Wi-Fi'), _('An open network has no password and no encryption: anyone nearby can join it. Choose WPA2/WPA3 and set a password. Changes apply after the next router restart: save them, then use System > Reboot. Until then, the old settings stay active.'));
		[['radio5', _('5 GHz'), ['36', '40', '44', '48']], ['radio24', _('2.4 GHz'), ['1', '2', '3', '4', '5', '6', '7', '8', '9', '10', '11', '12', '13']]].forEach(function(r) {
			var s = m.section(form.NamedSection, r[0], 'radio', r[1]), o;
			s.addremove = false;
			o = s.option(form.Flag, 'enabled', _('Enabled'));
			o.rmempty = false;
			o = s.option(form.Value, 'ssid', _('Network name'));
			o.datatype = 'maxlength(32)';
			o.rmempty = false;
			o = s.option(form.ListValue, 'security', _('Security'));
			o.value('wpa2wpa3', _('WPA2/WPA3 (recommended)'));
			o.value('wpa3', _('WPA3 only (newer devices)'));
			o.value('wpa2', _('WPA2 only'));
			o.value('open', _('Open (no password)'));
			o = s.option(form.Value, 'key', _('Password'), _('8 to 63 characters'));
			o.password = true;
			o.datatype = 'and(minlength(8),maxlength(63))';
			o.rmempty = false;
			o.depends({ security: 'open', '!reverse': true });
			o.retain = true;
			o = s.option(form.ListValue, 'channel', _('Channel'));
			r[2].forEach(function(c) { o.value(c); });
			if (r[0] == 'radio24') {
				o = s.option(form.ListValue, 'width', _('Channel width'), _('20 MHz works with all devices. 40 MHz can be faster, but some smart-home devices cannot join it.'));
				o.value('20', _('20 MHz (recommended)'));
				o.value('40', _('40 MHz'));
				o.default = '20';
			}
		});
		return m.render();
	}
});
