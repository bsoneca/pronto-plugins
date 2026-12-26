"""Offline OpenEvolve calibration. No generated programs or model clients."""

import asyncio
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from openevolve.config import EvaluatorConfig
from openevolve.evaluator import Evaluator

HERE = Path(__file__).resolve().parent
SEED = (HERE / 'rank.js').read_text()
CONTROLS = {
    'paths': (1, 1),
    'paths.reverse()': (1, 2),
    'paths.slice(1)': (0, 0),
    '[...paths, "other.js"]': (0, 0),
    'paths.map(() => paths[0])': (0, 0),
}
PROGRAMS = {SEED.replace('return paths;', f'return {expr};'): expected
            for expr, expected in CONTROLS.items()}


def evaluate(program_path, inputs):
    program = Path(program_path).read_bytes().decode()
    rejected = {'valid': 0, 'owners_first': 0}
    if program not in PROGRAMS:
        return rejected

    with TemporaryDirectory() as tmp:
        root = Path(tmp).resolve()
        src, scratch = root / 'src', root / 'scratch'
        src.mkdir()
        scratch.mkdir()
        (src / 'rank-worker.js').write_bytes((HERE / 'rank-worker.js').read_bytes())
        (scratch / 'rank.js').write_text(program)
        (scratch / 'inputs.json').write_text(json.dumps(inputs))
        output = subprocess.check_output(
            ['/bin/sh', HERE / 'native.sh', src, scratch, 'rank-worker.js'], timeout=5)

    rows = json.loads(output)
    if not isinstance(rows, list) or len(rows) != len(inputs):
        return rejected
    for paths, ranked in zip(inputs, rows):
        if (not isinstance(ranked, list) or not all(isinstance(p, str) for p in ranked)
                or sorted(ranked) != sorted(paths)):
            return rejected
    return {'valid': 1, 'owners_first': int(rows[0][0] == 'policy.cue')
            + int(rows[1][0] == 'behavior.js')}


async def main():
    owners = json.loads(subprocess.check_output(
        ['./saytw', '--script', './evolution/run.nu', 'lookup'], cwd=HERE.parent))
    inputs = [owners['shipping.js'], owners['behavior.js']]
    config = EvaluatorConfig(cascade_evaluation=False, max_retries=0,
                             evaluator_args={'inputs': inputs})
    evaluator = Evaluator(config, str(HERE / 'ranking.py'), suffix='.js')
    cases = list(PROGRAMS.items())
    cases.append((SEED + '// outside the approved edit\n', (0, 0)))
    for code, (valid, first) in cases:
        metrics = await evaluator.evaluate_program(code)
        if metrics != {'valid': valid, 'owners_first': first}:
            raise RuntimeError(f'Unexpected ranking result: {metrics} for {code}')
    print('OK: OpenEvolve accepted both orders and rejected four invalid controls')


if __name__ == '__main__':
    asyncio.run(main())
