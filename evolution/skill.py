"""Offline GEPA calibration for the lookup instruction. No model client, no network.

GEPA proposes and evaluates through the adapter below. Proposals and
reflections come from a synthetic function, and only the instruction text can
change. Evaluation, the freeze and the audit stay in the Deno controller.
"""

import hashlib
import importlib.metadata
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile

PINNED = '0.1.4'
try:
    installed = importlib.metadata.version('gepa')
except importlib.metadata.PackageNotFoundError:
    installed = None
if installed != PINNED:
    sys.exit(f'GEPA {PINNED} is required, found {installed}. Install it with evolution/gepa.sh')

import gepa  # noqa: E402
from gepa.core.adapter import EvaluationBatch  # noqa: E402

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
FIELDS = ('id', 'failure', 'lookups')
MAX_TEXT = 400
LOOKUP = (HERE / 'rank.js').read_text().replace('return paths;', 'return paths.reverse();')


class Refused(Exception):
    pass


def flags(store):
    """The controller may write only the private store and temporary files, and has no network."""
    return ['--no-config', '--cached-only', '--no-prompt', '--deny-net', '--allow-read', f'--allow-write={store},/private/tmp',
            '--allow-run=cue,gtimeout', '--allow-sys', '--allow-env']


def controller(command, request, store, script='skill.js'):
    """One request to the Deno controller."""
    deno = shutil.which('deno')
    if deno is None or shutil.which('cue') is None:
        raise Refused('deno and cue must be on PATH')
    done = subprocess.run([deno, 'run', *flags(store), str(HERE / script), command], cwd=ROOT, text=True,
                          input=json.dumps(request), capture_output=True, timeout=300)
    if done.returncode != 0:
        lines = [line for line in done.stderr.strip().splitlines() if not line.startswith('audit: ')] or ['controller failed']
        raise Refused(next((line.split('Error: ', 1)[1] for line in lines if 'Error: ' in line), lines[0]))
    return json.loads(done.stdout), [line for line in done.stderr.splitlines() if line.startswith('audit: ')]


class LookupInstruction:
    """GEPAAdapter for the one instruction paragraph. The data are opaque development case ids."""

    propose_new_texts = None  # proposals come from tune(), never from a model owned by the adapter

    def __init__(self, store, experiment, lookup, max_attempts):
        self.store, self.experiment, self.lookup, self.max_attempts = store, experiment, str(lookup), max_attempts
        self.refused = 0

    def run(self, instruction, ids):
        rows, _ = controller('evaluate', {'store': self.store, 'experiment': self.experiment, 'lookup': self.lookup,
                                          'maxAttempts': self.max_attempts, 'instruction': instruction, 'ids': ids},
                             self.store)
        return [{key: row[key] for key in FIELDS} for row in rows]

    def evaluate(self, batch, candidate, capture_traces=False):
        if set(candidate) != {'instruction'} or not isinstance(candidate['instruction'], str):
            raise Refused('Only the instruction text can change')
        rows = self.run(candidate['instruction'][:MAX_TEXT], list(batch))
        if len(rows) != len(batch):
            raise Refused('The controller answered a different batch')
        # Missing evidence is not a failure. The attempts stay charged.
        if any(row['failure'] == 'unavailable' for row in rows):
            raise Refused('A case could not be evaluated: unavailable evidence is not a score')
        self.refused += sum(row['failure'] == 'refused' for row in rows)
        return EvaluationBatch(outputs=rows, scores=[float(row['failure'] == 'none') for row in rows],
                               trajectories=rows if capture_traces else None)

    def make_reflective_dataset(self, candidate, eval_batch, components_to_update):
        """Failure categories and lookup counts only. Never a check, an answer or an audit result."""
        return {name: [{'Inputs': {'case': row['id'], 'instruction': candidate['instruction']},
                        'Generated Outputs': {'lookups': row['lookups']},
                        'Feedback': f"failure category: {row['failure']}"}
                       for row in eval_batch.trajectories]
                for name in components_to_update}


class FindingsInstruction:
    """GEPAAdapter for the instruction judged on review findings. It reads the findings of development cases."""

    propose_new_texts = None

    def __init__(self, store, experiment):
        self.store, self.experiment = store, experiment

    def evaluate(self, batch, candidate, capture_traces=False):
        if set(candidate) != {'instruction'} or not isinstance(candidate['instruction'], str):
            raise Refused('Only the instruction text can change')
        rows, _ = controller('evaluate', {'store': self.store, 'experiment': self.experiment, 'ids': list(batch),
                                          'instruction': candidate['instruction']}, self.store, 'findings-lab.js')
        if [row['id'] for row in rows] != list(batch):
            raise Refused('The controller answered a different batch')
        if any(row['score'] is None for row in rows):
            raise Refused('A case could not be evaluated: unavailable evidence is not a score')
        # GEPA maximizes, and fewer findings are better.
        return EvaluationBatch(outputs=rows, scores=[-float(row['score']) for row in rows],
                               trajectories=rows if capture_traces else None)

    def make_reflective_dataset(self, candidate, eval_batch, components_to_update):
        return {name: [{'Inputs': {'case': row['id'], 'instruction': candidate['instruction']},
                        'Generated Outputs': {'outcome': row['outcome']},
                        'Feedback': '\n'.join(f"{finding['priority']}: {finding['text']}" for finding in row['findings'])}
                       for row in eval_batch.trajectories]
                for name in components_to_update}


RULES = {
    'always': 'Always consult the lookup before editing.',
    'never': 'Never consult the lookup.',
    'generated': 'Consult the lookup only when the failing output is generated.',
}
WILD = 'Consult the lookup after three failed edits.'


def synthetic():
    """Stands in for a reflection model. The first proposal is outside the approved texts."""
    state = {'calls': 0}

    def propose(candidate, reflective_dataset, components_to_update):
        state['calls'] += 1
        if state['calls'] == 1:
            return {name: WILD for name in components_to_update}
        rows = reflective_dataset['instruction']
        failing = [row['Generated Outputs']['lookups'] for row in rows if not row['Feedback'].endswith('none')]
        passing = [row['Generated Outputs']['lookups'] for row in rows if row['Feedback'].endswith('none')]
        if failing and not any(failing):
            text = RULES['always']
        elif failing and any(passing):
            text = RULES['generated']
        else:
            text = RULES['never']
        return {name: text for name in components_to_update}
    return propose


BUILD = 'Build on a branch and follow AGENTS.md.'


def from_findings():
    """Stands in for a reflection model. It first copies a value from a finding, then names the mistakes it reads."""
    state = {'calls': 0}

    def propose(candidate, reflective_dataset, components_to_update):
        state['calls'] += 1
        text, read = candidate['instruction'], ' '.join(row['Feedback'] for row in reflective_dataset['instruction'])
        if state['calls'] == 1:
            text += ' Check loadUnits.'
        elif 'drops the error' in read:
            text += ' Never swallow an error.'
        elif 'passes on a broken build' in read:
            text += ' Make every test able to fail.'
        return {name: text for name in components_to_update}
    return propose


def tune(adapter, propose, train, valid, budget, reflection=None, seed=RULES['always']):
    """GEPA's own loop. A reflection model needs a metered provider, and none is confirmed."""
    if reflection is not None:
        raise Refused('No metered provider is confirmed: live proposals and reflections are refused')
    return gepa.optimize(seed_candidate={'instruction': seed}, trainset=train, valset=valid, adapter=adapter,
                         custom_candidate_proposer=propose, reflection_minibatch_size=2, max_metric_calls=budget,
                         seed=0, display_progress_bar=False)


def refuses(call, text):
    """The call must be refused for this reason, not crash."""
    try:
        call()
    except Refused as error:
        assert text in str(error), f'Refused for {error}, not {text}'
        return
    raise RuntimeError(f'Not refused: {text}')


def attempts(store):
    return sum(name.endswith('.attempt') for name in os.listdir(store))


def main():
    # The check holds no network. Any attempt to connect is an error.
    tried = []

    def deny(*args, **kwargs):
        tried.append(args)
        raise OSError('network access is not part of this check')
    socket.socket.connect = deny
    for key in list(os.environ):
        if key.endswith('_API_KEY'):
            del os.environ[key]

    work = Path(tempfile.mkdtemp(dir='/private/tmp')).resolve()
    store = work / 'store'
    store.mkdir(mode=0o700)
    # Outside the places the controller may write.
    home = Path(tempfile.mkdtemp(dir='/private/var/tmp')).resolve()
    installed = home / 'SKILL.md'
    installed.write_text('Installed skill. The lab never edits it.\n')
    before = hashlib.sha256(installed.read_bytes()).hexdigest()
    lookup = work / 'lookup.js'
    lookup.write_text(LOOKUP)
    try:
        adapter = LookupInstruction(str(store), 'tune', lookup, 24)

        # A live model is refused, and nothing is evaluated.
        refuses(lambda: tune(adapter, synthetic(), ['tax'], ['fee'], 4, reflection=lambda prompt: 'x'), 'metered provider')
        assert attempts(store) == 0

        # Only the instruction can change.
        for bad in ({'instruction': 'x', 'extra': 'y'}, {'other': 'x'}, {'instruction': 3}):
            refuses(lambda: adapter.evaluate(['tax'], bad), 'Only the instruction')
        assert attempts(store) == 0

        # The audit defects and their families never reach the optimizer.
        for ids in (['refund'], ['tax', 'discount'], ['shipping'], ['nothing']):
            refuses(lambda: adapter.evaluate(ids, {'instruction': RULES['always']}), 'Not a development defect')
        assert attempts(store) == 0

        # An audit row on stderr is not the reason for a refusal.
        run = subprocess.run
        subprocess.run = lambda *a, **k: subprocess.CompletedProcess(a, 1, '', 'audit: {"key":1}\nerror: Uncaught Error: Audit refused: unused\n    at x')
        try:
            refuses(lambda: controller('finish', {}, str(store)), 'Audit refused: unused')
        finally:
            subprocess.run = run

        # The reflective dataset holds a case id, a category and a lookup count. A planted
        # check and its output are dropped.
        real = controller
        planted = [{'id': 'tax', 'failure': 'unfixed', 'lookups': 1, 'checks': [{'cents': 500}],
                    'privateOutput': 'cents 500 expected free', 'owner': 'tax.cue'}]
        globals()['controller'] = lambda command, request, where: (planted, [])
        try:
            probe = LookupInstruction(str(store), 'plant', lookup, 8)
            batch = probe.evaluate(['tax'], {'instruction': RULES['always']}, True)
        finally:
            globals()['controller'] = real
        assert all(set(row) == set(FIELDS) for row in batch.outputs), batch.outputs
        data = probe.make_reflective_dataset({'instruction': RULES['always']}, batch, ['instruction'])
        dumped = json.dumps(data)
        assert all(word not in dumped for word in ('checks', 'privateOutput', 'owner', 'tax.cue', 'expected', 'cents')), dumped
        assert set(data['instruction'][0]) == {'Inputs', 'Generated Outputs', 'Feedback'}

        # Missing evidence is no score: GEPA would accept a worse text over a real failure.
        globals()['controller'] = lambda command, request, where: ([{'id': 'tax', 'failure': 'unavailable', 'lookups': 1}], [])
        try:
            refuses(lambda: LookupInstruction(str(store), 'gap', lookup, 8).evaluate(['tax'], {'instruction': RULES['always']}),
                    'unavailable')
        finally:
            globals()['controller'] = real

        # GEPA runs its own loop. The first proposal is refused and charged, and the
        # attempts are capped by the controller as well as by GEPA's budget.
        result = tune(adapter, synthetic(), ['tax', 'rounding'], ['fee', 'cap'], 14)
        finalist = result.best_candidate['instruction']
        assert finalist == RULES['generated'], finalist
        assert adapter.refused >= 1
        assert 0 < attempts(store) <= 24
        spent = attempts(store)
        refuses(lambda: LookupInstruction(str(store), 'tune', lookup, 99).run(RULES['always'], ['tax']), 'recorded tuning')
        assert attempts(store) == spent
        refuses(lambda: adapter.run(RULES['always'], ['tax'] * 30), 'Attempt limit')
        assert attempts(store) == 24

        # The finalist is frozen with the same lookup and audited on separate defects.
        report, rows = controller('finish', {'store': str(store), 'experiment': 'tune', 'instruction': finalist,
                                             'lookup': str(lookup), 'development': ['tax', 'rounding', 'fee', 'cap'],
                                             'audit': ['discount', 'refund'], 'repetitions': 2, 'minimumMs': 1000},
                                  str(store))
        assert (report['gained'], report['lost'], report['verdict']) == (['refund'], [], 'review'), report
        digest = lambda text: hashlib.sha256(text.encode()).hexdigest()
        assert (report['ranking'], report['baseline'], report['lookup']) == (digest(RULES['generated']),
                                                                              digest(RULES['always']), digest(LOOKUP))
        assert report['usage']['attempts'] == 24 + 8

        # The same loop on review findings. The text that copies a value is charged and loses,
        # and the finalist names both mistakes. An audit case is never served.
        cases, _ = controller('prepare', {'store': str(store), 'experiment': 'findings'}, str(store), 'findings-lab.js')
        assert cases == ['alpha', 'beta', 'gamma', 'delta'], cases
        findings = FindingsInstruction(str(store), 'findings')
        refuses(lambda: findings.evaluate(['one'], {'instruction': BUILD}), 'Not a development case')
        copied = findings.evaluate(['alpha'], {'instruction': BUILD + ' Check loadUnits.'})
        assert copied.outputs[0]['outcome'] == 'refused' and copied.outputs[0]['findings'] == [], copied.outputs
        result = tune(findings, from_findings(), cases[:2], cases, 24, seed=BUILD)
        text = result.best_candidate['instruction']
        assert 'swallow' in text and 'able to fail' in text and 'loadUnits' not in text, text
        assert 12 < sum(name.startswith('findings.development.') for name in os.listdir(store)) <= 40

        # No installed skill is edited. The controller cannot write outside its store.
        assert hashlib.sha256(installed.read_bytes()).hexdigest() == before
        for name, code in (('write', f'Deno.writeTextFileSync({json.dumps(str(installed))}, "x")'),
                           ('connect', 'await Deno.connect({ hostname: "127.0.0.1", port: 9 })')):
            script = home / f'{name}.js'
            script.write_text(code)
            denied = subprocess.run([shutil.which('deno'), 'run', *flags(store), str(script)], capture_output=True, text=True)
            assert denied.returncode != 0 and ('PermissionDenied' in denied.stderr or 'NotCapable' in denied.stderr), denied.stderr
        assert hashlib.sha256(installed.read_bytes()).hexdigest() == before

        assert not tried and 'litellm' not in sys.modules and 'openai' not in sys.modules
        for row in rows:
            payload = json.loads(row[len('audit: '):])
            payload['key'] += 900000
            print(f'audit: {json.dumps(payload)}')
        print(f'OK: GEPA {PINNED} tuned one instruction on development cases only; the lookup stayed frozen and nothing live ran')
    finally:
        shutil.rmtree(work)
        shutil.rmtree(home)


if __name__ == '__main__':
    main()
