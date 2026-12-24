import { ACADEMY } from './hatch-src/src/spec/academy.js';
import { academyStates } from './hatch-src/src/academyui.js';

// A level-based unit without a fixed course, beside an unfinished unit.
ACADEMY.stages = [{ id: 1, units: [{ n: 1, levels: [{}, {}] }, { n: 2 }] }];
console.log(JSON.stringify(academyStates([])[0].units.map((unit) => unit.state)));
