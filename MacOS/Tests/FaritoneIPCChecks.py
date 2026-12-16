import argparse
import json
import os
import socket
import subprocess
import tempfile
import time
import uuid
from pathlib import Path


def run_mock(executable, scenario, features, script):
    with tempfile.TemporaryDirectory(prefix='bfi-ipc-', dir='/tmp') as directory, socket.socket(socket.AF_UNIX) as server:
        address = directory + '/control.sock'
        server.bind(address)
        server.listen(1)
        server.settimeout(5)
        with subprocess.Popen([executable, scenario, address, str(os.getpid())]) as client:
            try:
                connection, _ = server.accept()
                connection.settimeout(5)
                with connection, connection.makefile('rb') as reader:
                    def exchange(method, params, result=None, *, error=None, samples=()):
                        frame = json.loads(reader.readline())
                        assert frame['method'] == method and frame['params'] == params, frame
                        response = {'error': error} if error else {'result': result}
                        connection.sendall((json.dumps({'id': frame['id'], **response}) + '\n').encode())
                        for sequence, altitude in enumerate(samples, 1):
                            time.sleep(0.04)
                            state = dict(in_world=True, scene='Level', map_position=dict(x=4545.813, y=4226.2295),
                                         position=dict(y=altitude), camera=dict(heading_deg=303))
                            event = dict(event='player_state', seq=sequence, ts=time.monotonic_ns() // 1_000_000, data=state)
                            connection.sendall((json.dumps(event) + '\n').encode())

                    hello = {'game_build': '7.2.0+1257', 'protocol_version': 1}
                    caps = [dict(name=name, supported=True, available=available) for name, available in features.items()]
                    exchange('hello', hello, dict(hello, pid=os.getpid(), capabilities=caps))
                    script(exchange)
                    assert client.wait(timeout=3) == 0
            finally:
                if client.poll() is None:
                    client.kill()
    print(scenario, 'OK')


def pickup(exchange):
    for attempt in range(3):
        options = [dict(name=name, token=str(uuid.uuid4()), selected=index == (2 if attempt == 2 else 1))
                   for index, name in enumerate(['我在此处的声望', '测试甲', '测试乙'])]
        exchange('pickup.wait', {'after': '1'} if attempt == 2 else {},
                 dict(ready=True, options=options, revision='2' if attempt == 2 else '1'))
        if attempt == 0:
            exchange('pickup.take', {'token': options[2]['token']}, error=dict(code='E_BUSY', message='busy'))
            continue
        exchange('pickup.take', {'token': options[2]['token']},
                 dict(ready=True, picked=attempt == 2, selection_pending=attempt == 1))


def page(name):
    return dict(version=1, revision=str(uuid.uuid4()), page=name, ready=name != 'unknown',
                in_world=name == 'hud', foreground_verified=True, uptime_ms=time.monotonic_ns() // 1_000_000)


def viewport(exchange):
    exchange('ui.state', {}, page('map'))
    exchange('ui.state', {}, page('unknown'))


def toggle(exchange):
    before = page('hud')
    exchange('ui.state', {}, before)
    exchange('open_ui', dict(name='map', if_revision=before['revision']),
             dict(opened='map', verified=True, state=page('map')))


def landing(exchange, scenario):
    exchange('subscribe', dict(topics=['player_state'], hz=30), dict(topics=['player_state']))
    if scenario == 'on-map':
        exchange('ui.state', {}, page('map'))
    elif scenario == 'wrong-height':
        exchange('ui.state', {}, page('hud'), samples=[480])
    else:
        exchange('ui.state', {}, page('unknown'))
        exchange('ui.state', {}, page('hud'), samples=[490.37, 490.38, 490.37])
        exchange('ui.state', {}, page('hud' if scenario == 'landing' else 'map'))


def delayed_regions(exchange):
    exchange('subscribe', dict(topics=['player_state'], hz=30), dict(topics=['player_state']))
    revision = str(uuid.uuid4())

    def menu(names):
        return dict(page('map'), revision=revision, menu_open=bool(names), regions=names)

    closed = menu([])
    exchange('map.regions', {}, closed)
    time.sleep(2.3)
    exchange('map.open_regions', dict(if_revision=revision, uptime_ms=closed['uptime_ms']),
             dict(closed, issued=True))
    exchange('map.regions', {}, error=dict(code='E_TIMEOUT', message='Page request expired in queue'))
    stale = menu(['Old'])
    stale['uptime_ms'] -= 1000
    exchange('map.regions', {}, stale)
    opened = menu(['Mock A', 'Mock B'])
    exchange('map.regions', {}, opened)
    time.sleep(1.15)
    exchange('map.select_region', dict(name='Mock B', if_revision=revision, uptime_ms=opened['uptime_ms']),
             dict(opened, issued=True, name='Mock B'))
    exchange('map.regions', {}, menu([]))


def gathering(exchange, ambiguous=False):
    for attempt in range(2):
        snapshot = str(uuid.uuid4())
        options = [dict(name=name, token=str(uuid.uuid4()), selected=index == attempt)
                   for index, name in enumerate(['测试交互' if ambiguous else '测试甲', '测试交互'])]
        exchange('gathering.get_state', dict(v=1, include_options=True),
                 dict(v=1, ts=300, expires_ms=500, scene_id=42, pages=['InLevelMainPage'],
                      ready=True, in_world=True, snapshot=snapshot, options=options))
        if ambiguous:
            return
        exchange('gathering.execute', dict(v=1, snapshot=snapshot, op='interact', token=options[1]['token']),
                 dict(v=1, status='queued' if attempt else 'selection_pending', effect=None))


def goal_check(exchange, count):
    exchange('subscribe', dict(topics=['player_state'], hz=30), dict(topics=['player_state']))
    exchange('nav.approach', dict(nav_version=1, scene='Level', x=15, y=23, max_age_ms=250, radius_m=0.1,
             pickup_names=['甜甜花'], pickup_goal={'甜甜花': 2}, timeout_ms=120000, settle_mps=0.05, max_step_m=5),
             dict(nav_version=1, scene='Level', heading_deg=0, x=16, y=23, distance_m=1, ts=123, seq=1,
                  arrival='pickup', confirmed=False, pickup_counts={'甜甜花': 2}, pickup_observed={'甜甜花': count}))


def steered_route(exchange, scenario):
    exchange('subscribe', dict(topics=['player_state'], hz=30), dict(topics=['player_state']))
    point = dict(nav_version=1, scene='Level', x=15, y=23, max_age_ms=250)
    sample = dict(nav_version=1, scene='Level', heading_deg=0, y=23)
    exchange('nav.measure', point, dict(sample, seq=1, ts=100, x=55, distance_m=40))
    flying = scenario == 'glide-steer'
    legacy = scenario == 'ground-legacy'
    arrival = 'enter' if flying else 'settle'
    precise = dict(point, max_step_m=5, radius_m=0.1, settle_mps=0.05, timeout_ms=120000)
    params = dict(precise, arrival=arrival, sprint_until_m=None if flying else 20)
    if flying or legacy:
        params.update(radius_m=4, settle_mps=0.25, timeout_ms=45000)
    if not legacy:
        params['steer'] = True
    distance = 0.05 if scenario == 'ground-steer' else 3.5
    finished = dict(sample, confirmed=True, issued=True, speed_mps=6 if flying else 0)
    exchange('nav.traverse', params, dict(finished, seq=2, ts=200, x=15 + distance,
                                          distance_m=distance, arrival=arrival))
    if legacy:
        exchange('nav.approach', precise, dict(finished, seq=3, ts=300, x=15.05, distance_m=0.05))


def run_fixture(executable, scenario, host_path, mode):
    with tempfile.TemporaryDirectory(prefix='bfi-ipc-', dir='/tmp') as directory:
        with subprocess.Popen([host_path, directory, mode], stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, text=True) as host:
            try:
                assert host.stdout.readline().strip() == 'ready'
                if scenario not in ('navigation', 'cancel', 'traverse') and not scenario.startswith('route-pick-'):
                    subprocess.run([executable, scenario, directory + '/control.sock', str(host.pid)],
                                   check=True, timeout=8)
                    print(scenario, 'OK')
                    return

                def tick(command):
                    print(command, file=host.stdin, flush=True)
                    return host.stdout.readline().strip()

                assert tick('outside') == 'released'
                with subprocess.Popen([executable, scenario, directory + '/control.sock', str(host.pid)]) as client:
                    try:
                        deadline = time.monotonic() + 6
                        moved = False
                        while client.poll() is None and time.monotonic() < deadline:
                            time.sleep(0.015)
                            inside = scenario != 'cancel' and moved
                            expected = 'pulse' if scenario == 'traverse' else 'forward'
                            if scenario.startswith('route-pick-'):
                                expected = 'picked'
                            moved |= tick('inside' if inside else 'outside') == expected
                        assert client.wait(timeout=1) == 0 and moved
                        time.sleep(0.05)
                        assert tick('outside') == 'released'
                    finally:
                        if client.poll() is None:
                            client.kill()
            finally:
                if host.poll() is None:
                    host.terminate()
    print(scenario, 'OK')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('executable', type=Path)
    parser.add_argument('--navigation', type=Path)
    parser.add_argument('--avatar', type=Path)
    parser.add_argument('--combat', type=Path)
    parser.add_argument('--integrated', type=Path)
    args = parser.parse_args()
    if args.integrated:
        run_fixture(args.executable, 'integrated', args.integrated, '--integration')
    run_mock(args.executable, 'pickup', {'pickup.native': True, 'pickup.watch': True}, pickup)
    ui = {'ui.state': True, 'ui.revision': True, 'ui.open': True, 'ui.close': True, 'map.view': False}
    run_mock(args.executable, 'map', ui, viewport)
    run_mock(args.executable, 'toggle', ui, toggle)
    regions = {'player.position': True, 'player.camera': True, 'map.regions': True,
               'map.open_regions': True, 'map.select_region': True}
    run_mock(args.executable, 'delayed-regions', regions, delayed_regions)
    for scenario in ('landing', 'wrong-height', 'on-map', 'left-hud'):
        run_mock(args.executable, scenario, regions | ui, lambda exchange: landing(exchange, scenario))
    gather = {'gathering.get_state': True, 'gathering.execute': True}
    run_mock(args.executable, 'gathering', gather, gathering)
    run_mock(args.executable, 'ambiguous', gather, lambda exchange: gathering(exchange, True))
    if args.avatar:
        run_fixture(args.executable, 'avatar', args.avatar, 'avatar-actions')
    if args.combat:
        run_fixture(args.executable, 'combat', args.combat, 'combat')
    nav = {'player.position': True, 'player.camera': True, 'nav.measure': True, 'nav.drive': True,
           'nav.traverse': True, 'nav.pulse': True, 'nav.approach': True}
    for scenario, count in [('goal', 2), ('goal-short', 1)]:
        run_mock(args.executable, scenario, nav | {'pickup.native': True, 'nav.pickup': True, 'nav.pickup_goal': True},
                 lambda exchange: goal_check(exchange, count))
    for scenario in ('ground-steer', 'ground-legacy', 'ground-wide', 'glide-steer'):
        features = nav if scenario == 'ground-legacy' else nav | {'nav.traverse.steer': True}
        run_mock(args.executable, scenario, features, lambda exchange: steered_route(exchange, scenario))
    if args.navigation:
        for name in ('navigation', 'cancel', 'traverse', 'route-pick-walk', 'route-pick-run'):
            run_fixture(args.executable, name, args.navigation, '--navigation-fixture')
