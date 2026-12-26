// Load converter.uc and the schema from the MT image tree, plus the same
// datconf C module compiled for the native test interpreter.
'use strict';
import { convert } from 'mtwifi.converter';

for (let item in [
	['2g', 'EHT20', 'sae-mixed', 1, false, 'WPA2PSKMIXWPA3PSK', 'CCMP128', 0],
	['5g', 'EHT80', 'sae-mixed', 1, false, 'WPA2PSKMIXWPA3PSK', 'CCMP128', 2],
	['2g', 'EHT20', 'psk2', 1, false, 'WPA2PSK', 'AES', 0],
	['2g', 'EHT20', 'sae', 2, true, 'WPA3PSK', 'CCMP128,GCMP256', 0],
	['5g', 'EHT160', 'sae', 2, true, 'WPA3PSK', 'CCMP128,GCMP256', 3]
]) {
	let mlo = item[4];
	let dat = convert({
		config: { band: item[0], country: 'CN', htmode: item[1], channel: 'auto', noscan: false },
		interfaces: { ap: {
			mtwifi_ifname: 'ra0',
			config: {
				mode: 'ap', encryption: item[2], ieee80211w: item[3], mlo,
				ifname: mlo ? 'ap-mld0' : null, sae_pwe: item[2] == 'psk2' ? null : 2
			}
		} }
	}).values;
	let first = k => split('' + dat[k], ';')[0];
	assert(first('AuthMode') == item[5] && first('EncrypType') == item[6], 'auth and cipher');
	assert(first('PMFMFPC') == '1' && first('PMFMFPR') == (mlo ? '1' : '0'), 'PMF');
	assert(first('SKUenable') == '1' && first('BFBACKOFFenable') == '1' && first('PsuSkuEnable') == '1', 'SKU');
	assert(first('CountryCode') == 'CN' && first('Channel') == '0', 'region and automatic channel');
	assert(int(first('EHT_ApBw')) == item[7] && first('MldGroup') == (mlo ? '1' : '0'), 'width and MLO');
	print('PASS ', item[0], ' ', item[1], ' ', item[2], ' ', first('EncrypType'), ' PMF=', item[3], '\n');
}
