// Append to the width_plan() function in luci.onboarding.
let sample = { modes: [ 'EHT80', 'EHT160' ], mhz: 5180, channel: 36, channels: [], survey: [] };
for (let i = 36; i <= 64; i += 4)
	push(sample.channels, { channel: i, mhz: 5000 + 5 * i, restricted: false, flags: [] });
assert(width_plan('auto', 0, {}, false, true).width == 'EHT160', 'initial split or MLO');
assert(width_plan('auto', 0, sample, false, false).width == 'EHT160', 'complete group');
assert(width_plan('keep', 0, sample, true, false).width == null, 'manual channel preserved');
assert(width_plan('80', 0, sample, false, false).width == 'EHT80', 'manual 80');
assert(width_plan('auto', 0, {}, false, false).reason == 'unknown', 'no live reading');
assert(width_plan('auto', 3, sample, false, false).reason == 'region', 'incomplete region');
assert(width_plan('auto', 0, sample, true, false).reason == 'relay', 'shared uplink');
sample.survey = [ { mhz: 5180, noise: -95, active_time: 1200, busy_time: 900 } ];
assert(width_plan('auto', 0, sample, false, false).reason == 'busy', 'busy');
assert(width_plan('160', 0, sample, false, false).width == 'EHT160', 'manual 160');
sample.channels[5].restricted = true;
assert(width_plan('160', 0, sample, false, false).reason == 'channels', 'restricted channel');
sample.modes = [ 'EHT80' ];
assert(width_plan('auto', 0, sample, false, false).reason == 'capability', 'radio limitation');
print('PASS startup, split, keep, 80/160, region, DFS restrictions, survey, WISP, missing capabilities\n');
