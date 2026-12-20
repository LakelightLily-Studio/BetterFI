import argparse
import json
import os
import socket
import subprocess
import tempfile
import time
import uuid
from pathlib import Path


def run_mock(executable, scenario, features, script, *, cold_start=False):
    with tempfile.TemporaryDirectory(prefix='bfi-ipc-', dir='/tmp') as directory, socket.socket(socket.AF_UNIX) as server:
        address = directory + '/control.sock'
        if not cold_start:
            server.bind(address)
            server.listen(1)
        server.settimeout(5)
        with subprocess.Popen([executable, scenario, address, str(os.getpid())]) as client:
            try:
                if cold_start:
                    # 客户端先启动，中继延迟监听，首次握手时实时拾取尚未释放输入。
                    time.sleep(0.4)
                    server.bind(address)
                    server.listen(1)
                    busy, _ = server.accept()
                    with busy, busy.makefile('rb') as stream:
                        hello = json.loads(stream.readline())
                        assert hello['method'] == 'hello'
                        caps = [dict(name=name, supported=True, available=name != 'combat.action',
                                     reason='E_BUSY' if name == 'combat.action' else None) for name in features]
                        result = dict(hello['params'], pid=os.getpid(), capabilities=caps)
                        busy.sendall((json.dumps(dict(id=hello['id'], result=result)) + '\n').encode())
                        assert stream.readline() == b''
                connection, _ = server.accept()
                connection.settimeout(5)
                with connection, connection.makefile('rb') as reader:
                    def exchange(method, params, result=None, *, error=None, samples=()):
                        frame = json.loads(reader.readline())
                        assert frame['method'] == method and frame['params'] == params, frame
                        # 等待客户端真正请求后再生成有时效的快照。
                        if callable(result):
                            result = result()
                        response = {'error': error} if error else {'result': result}
                        connection.sendall((json.dumps({'id': frame['id'], **response}) + '\n').encode())
                        for sequence, altitude in enumerate(samples, 1):
                            time.sleep(0.04)
                            state = dict(in_world=True, scene='Level', map_position=dict(x=4545.813, y=4226.2295),
                                         position=dict(y=altitude), camera=dict(heading_deg=303))
                            event = dict(event='player_state', seq=sequence, ts=time.monotonic_ns() // 1_000_000, data=state)
                            connection.sendall((json.dumps(event) + '\n').encode())

                    hello = {'game_build': '7.3.0+1277', 'protocol_version': 1}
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


def equipment(exchange, changed=False, *, leave=False, invalid=False, generic=False, missing=False, auto_close=False, race=False, wrong_page=False, already=False, activation=None,
              name='风物之诗琴', icon='UI_ItemIcon_220025'):
    if leave:
        exchange('ui.state', {}, page('unknown'))
        exchange('instrument.bag', dict(name=name, action='status'), dict(name=name, status='playing', scene_id=-35))
        exchange('instrument.bag', dict(name=name, action='leave', scene_id=-35),
                 dict(name=name, submitted=True, action='close' if invalid else 'leave'))
        if invalid:
            return
        exchange('ui.state', {}, page('unknown'))
    before = page('hud')
    exchange('ui.state', {}, before)
    token = str(uuid.uuid4())
    unavailable = dict(source='unavailable')
    member = dict(name='test', identity='a', slot=1, health=unavailable, skill=unavailable,
                  burst=dict(source='unavailable', cooldown=unavailable))
    avatar = dict(version=2, seq=2, ready=True, scene_id=-35, ttl_ms=250, uptime_ms=time.monotonic_ns() // 1_000_000,
                  active_slot=1, actor='a', token=token, members=[member], events=[], scope='visible_hud',
                  active_slot_source='matched_object_tag', gadget=dict(key_z=True, icon=icon))
    initial = dict(avatar, seq=1, token=str(uuid.uuid4()))
    if not already:
        initial['gadget'] = dict(key_z=True, icon='UI_ItemIcon_220066' if name != '老旧的诗琴' else 'UI_ItemIcon_220025')
    exchange('avatar.state', {}, dict(avatar=initial))
    if not already:
        exchange('open_ui', dict(name='bag', if_revision=before['revision']),
                 dict(opened='bag', verified=True, state=page('bag')))
        for state, action in [('other_tab', 'tab'), ('select', 'select'), ('select', None),
                              ('replace', 'equip'), ('equipped', 'close')]:
            if state == 'equipped':
                if wrong_page:
                    exchange('ui.state', {}, page('map'))
                    return
                if race:
                    exchange('ui.state', {}, lambda: page('bag'))
                    exchange('instrument.bag', dict(name=name, action='status'),
                             error=dict(code='E_NOT_READY', message='Inventory control unavailable'))
                if auto_close or race:
                    exchange('ui.state', {}, dict(page('hud'), ready=False, in_world=False, reason='world_not_ready'))
                    exchange('ui.state', {}, lambda: page('hud'))
                    break
                exchange('ui.state', {}, lambda: page('bag'))
            scene = 9 if changed and state == 'select' else -35
            exchange('instrument.bag', dict(name=name, action='status'), dict(name=name, scene_id=scene, status=state))
            if scene == 9:
                return
            if missing and action == 'select':
                exchange('instrument.bag', dict(action=action, name=name, scene_id=scene),
                         error=dict(code='E_NOT_READY', message='Inventory control unavailable'))
                return
            if action:
                exchange('instrument.bag', dict(action=action, name=name, scene_id=scene), dict(submitted=True, name=name, action=action))
    hud = page('hud')
    exchange('ui.state', {}, lambda: dict(hud, uptime_ms=time.monotonic_ns() // 1_000_000))
    avatar['uptime_ms'] = time.monotonic_ns() // 1_000_000
    if generic:
        avatar['gadget']['icon'] = 'UI_Icon_Switch_QU'
        for i in range(20):
            if i:
                exchange('ui.state', {}, lambda: page('hud'))
            avatar.update(seq=i+2, token=str(uuid.uuid4()), uptime_ms=time.monotonic_ns() // 1_000_000)
            exchange('avatar.state', {}, dict(avatar=avatar))
        return
    def inspect(name):
        exchange('ui.inspect', dict(path=[]), dict(ready=True, children=[dict(index=4, name=name)]))

    if activation == 'busy':
        exchange('avatar.state', {}, dict(avatar=dict(avatar, gadget=dict(avatar['gadget'], usable=False))))
        exchange('ui.state', {}, dict(hud, uptime_ms=time.monotonic_ns() // 1_000_000))
        avatar.update(seq=3, token=str(uuid.uuid4()), uptime_ms=time.monotonic_ns() // 1_000_000)
    for attempt in range(3):
        if attempt:
            current = dict(hud, uptime_ms=time.monotonic_ns() // 1_000_000)
            if activation == 'changed':
                current['revision'] = str(uuid.uuid4())
            exchange('ui.state', {}, current)
            if activation == 'changed':
                return
            avatar.update(seq=attempt+2, token=str(uuid.uuid4()), uptime_ms=time.monotonic_ns() // 1_000_000)
        exchange('avatar.state', {}, dict(avatar=avatar))
        exchange('gadget.activate', dict(version=2, token=avatar['token'], icon=icon),
                 dict(submitted=True, evidence='input_released'))
        if activation == 'transition':
            for _ in range(14):
                inspect('LoadingPage')
        if activation not in ('cooldown', 'changed', 'timeout') or (activation == 'cooldown' and attempt == 2):
            inspect('InLevelInstrumentPage')
            return
        for _ in range(12 if attempt < 2 else 20):
            inspect('InLevelMainPage')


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


def fishing_prepare_bait(exchange):
    # 准备页上多个控件同名。先换饵，回读选中 ID，再确认并返回准备页启动。
    def state(phase, actions, expected=None, selected=None):
        rows = [dict(name='Content', enabled=True, action=action, token=str(uuid.uuid4()), bait_id=bait)
                for action, bait in actions]
        page = 'FishesPrepareDialog' if phase in ('prepare', 'bait') else 'MockFishingPage'
        exchange('gathering.fishing', dict(v=1), dict(v=1, ts=20, expires_ms=220, scene_id=-42,
                 pages=[page], fishing=dict(phase=phase, controls=rows, selected_bait=selected)))
        if expected is not None:
            row = rows[expected]
            exchange('gathering.fishing_press', dict(v=1, token=row['token']),
                     dict(v=1, action=row['action'], scene_id=-42, submitted=True))

    prepare = [('start', None), (None, None), ('open_bait', None)]
    baits = [('select_bait', 111025), ('select_bait', 111026), ('confirm_bait', None)]
    state('prepare', prepare, 2)
    state('bait', baits, 1, 111025)
    state('bait', baits, None, 111025)
    state('bait', baits, 2, 111026)
    state('prepare', prepare, None, 111023)
    state('prepare', prepare, 0, 111026)
    state('ready', [('open_bait', None)])
    state('bite', [('lift', None)], 0)


def fishing_transition(exchange, scenario):
    # 大世界进场后暂时无活动页，回读旧状态时不得再次提交交互或开始按钮。
    def panel(phase, action=None, scene=-42):
        token = str(uuid.uuid4())
        pages = ['InLevelMainPage'] if phase == 'world' else ['MockFishingPage']
        controls = [] if not action else [dict(name='MockButton', action=action, enabled=True, token=token)]
        exchange('gathering.fishing', dict(v=1), dict(v=1, ts=40, expires_ms=240, scene_id=scene,
                 pages=pages, fishing=dict(phase=phase, controls=controls, selected_bait=111026 if phase == 'prepare' else None)))
        return token

    def press(token, action):
        exchange('gathering.fishing_press', dict(v=1, token=token),
                 dict(v=1, action=action, scene_id=-42, submitted=True))

    panel('world')
    snapshot, token = str(uuid.uuid4()), str(uuid.uuid4())
    exchange('gathering.get_state', dict(v=1, include_options=True),
             dict(v=1, ts=100, expires_ms=300, scene_id=-42, pages=['InLevelMainPage'],
                  ready=True, in_world=True, snapshot=snapshot,
                  options=[dict(name='钓鱼', token=token, selected=True)]))
    exchange('gathering.execute', dict(v=1, snapshot=snapshot, op='interact', token=token),
             dict(v=1, status='queued', effect=None))
    exchange('gathering.fishing', dict(v=1), error=dict(code='E_NOT_READY', message='transition'))
    panel('world')
    press(panel('prepare', 'start'), 'start')
    panel('prepare', 'start')
    if scenario == 'fish-scene-change':
        panel('bite', 'lift', scene=7)
        return
    if scenario.startswith('fish-hud'):
        # 国服 7.3 实机经过过场回到主界面。模拟换饵键消失、手动收竿和退出。
        def hud(waiting=False, exited=False):
            panel('world')
            def inspect(path, *rows):
                items = [dict(index=i, name=name, **(extra[0] if extra else {})) for i, name, *extra in rows]
                exchange('ui.inspect', dict(path=path), dict(ready=True, page='InLevelMainPage' if path else '', children=items))
            inspect([], (0, 'InLevelMainPage'))
            inspect([0], (0, 'GrpMainPage'))
            inspect([0, 0], (3, 'ActionPanelContainer'), (19, 'MapInfo'))
            if exited:
                inspect([0, 0, 19], (5, 'GrpMiniMap'))
                return
            inspect([0, 0, 19], (0, 'BtnExitDungeon'))
            inspect([0, 0, 3], (1, 'ActionBtnPanel'))
            inspect([0, 0, 3, 1], (0, 'GrpSkill'))
            path = [0, 0, 3, 1, 0]
            inspect(path, (8, 'Skill1Grp'), (9, 'Skill3Grp'), (11, 'Skill4Grp'))
            inspect(path + [8], (0, 'Slot1'))
            inspect(path + [8, 0], (0, 'ActionBtn_Skill1(Clone)'))
            inspect(path + [8, 0, 0], (6, 'ImgHighlight', dict(button=True)))
            if waiting:
                inspect(path + [9], (0, 'Slot3'))
                inspect(path + [9, 0])
            else:
                inspect(path + [9], (0, 'Slot3'), (1, 'Slot3Key'))
                inspect(path + [9, 0], (0, 'ActionBtn_Skill2(Clone)', dict(components=['MonoBattleBtn'])))

        exchange('gathering.fishing', dict(v=1), dict(v=1, ts=40, expires_ms=240, scene_id=-42,
                 pages=['InLevelCutScenePage'], fishing=dict(phase='unknown', controls=[])))
        hud()
        if scenario == 'fish-hud-exit':
            hud(exited=True)
            return
        # 即使本机 IPC 极快，第二次采样也要跨过稳定窗口。
        time.sleep(0.30)
        hud()
        if scenario in ('fish-hud-aim', 'fish-hud-mismatch'):
            fish = [dict(model='Animal_Fishable_Maritime_Aspidorhynchus_01_03(Clone)', dx=1, dy=0, dz=4)]
            if scenario == 'fish-hud-aim':
                fish.append(dict(model='Animal_Fishable_Maritime_Cheirolepis_01_02(Clone)', dx=0, dy=-1, dz=5))
            def pond(facing):
                exchange('gathering.get_state', dict(v=1, include_pond=True),
                         dict(v=1, ready=True, in_world=True, pages=['InLevelMainPage'], scene_id=-42,
                              ts=40, expires_ms=240, camera=dict(heading_deg=facing), entities=fish))
            pond(195)
            if scenario == 'fish-hud-mismatch':
                return
            exchange('nav.turn', dict(nav_version=1, scene='Level', max_age_ms=200, heading_deg=180,
                                      tolerance_deg=2, timeout_ms=2500), dict(nav_version=1, confirmed=True, heading_deg=181))
            hud()
            pond(181)
        exchange('combat.state', dict(version=1), dict(version=1, seq=42, ts=100, observed=False, in_world=True))
        panel('world')
        exchange('combat.action', dict(version=1, key='MouseLeft', confirm='input', duration_ms=85, timeout_ms=1085),
                 dict(version=1, confirm='input', submitted=True, key_up=True, baseline_seq=43, submitted_ms=110))
        hud()
        hud(waiting=True)
        hud()
        return
    panel('ready', 'open_bait')
    panel('waiting')
    press(panel('bite', 'lift'), 'lift')


def fishing_entry(exchange, scenario):
    # 提交后只允许读取页面。切场景和未知页都不能算进入成功。
    snapshot, token = str(uuid.uuid4()), str(uuid.uuid4())
    exchange('gathering.get_state', dict(v=1, include_options=True),
             dict(v=1, ts=100, expires_ms=300, scene_id=-42, pages=['InLevelMainPage'],
                  ready=True, in_world=True, snapshot=snapshot,
                  options=[dict(name='钓鱼', token=token, selected=True)]))
    exchange('gathering.execute', dict(v=1, snapshot=snapshot, op='interact', token=token),
             dict(v=1, status='queued', effect=None))
    exchange('gathering.get_state', dict(v=1, include_options=False),
             dict(v=1, ready=True, scene_id=-42, pages=['InLevelMainPage']))
    exchange('gathering.get_state', dict(v=1, include_options=False),
             dict(v=1, ready=True, scene_id=43 if scenario == 'fish-changed' else -42,
                  pages=['UnknownPage' if scenario == 'fish-unknown' else 'MockFishingPage']))


def gathering(exchange, ambiguous=False):
    # 刚切回游戏时主界面已可见，但输入仍被上一任务占用。此时只能重读，不得执行交互。
    if not ambiguous:
        exchange('gathering.get_state', dict(v=1, include_options=True),
                 dict(v=1, ts=100, scene_id=42, pages=['InLevelMainPage'], ready=True, in_world=True))
        exchange('gathering.get_state', dict(v=1, include_options=True),
                 dict(v=1, ts=200, expires_ms=400, scene_id=42, pages=['InLevelMainPage'],
                      ready=True, in_world=True, snapshot=str(uuid.uuid4()), options=[]))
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
    parser.add_argument('--fishing', type=Path)
    args = parser.parse_args()
    subprocess.run([args.executable, 'native-only'], check=True, timeout=8)
    print('native-only OK')
    def native_combat(exchange):
        unknown = dict(version=1, seq=42, ts=100, observed=False, in_world=True, engaged=False)
        exchange('combat.state', dict(version=1), unknown)
        observed = dict(unknown, observed=True, engaged=True, observed_ms=99, expires_ms=349,
                        actor_id='1', epoch='2', target_present=True, target=dict(id='3', yaw_error_deg=30))
        exchange('combat.state', dict(version=1), observed)
        exchange('combat.state', dict(version=1), unknown)
        exchange('combat.action', dict(version=1, key='MouseLeft', confirm='input', duration_ms=65, timeout_ms=1065),
                 dict(version=1, confirm='input', submitted=True, key_up=True, baseline_seq=42, submitted_ms=101))
        exchange('combat.state', dict(version=1), unknown)
        exchange('input.combo', dict(steps=[
            dict(method='input.key', key='E', action='down', duration_ms=3000),
            dict(method='wait', duration_ms=220),
            dict(method='input.key', key='MouseMiddle', action='press', duration_ms=65),
            dict(method='input.key', key='E', action='up')]), dict(completed=True))
        exchange('combat.state', dict(version=1), dict(observed, expires_ms=100))
    run_mock(args.executable, 'native-combat', {'combat.state': True, 'combat.action': True, 'input.keyboard': True}, native_combat)
    run_mock(args.executable, 'native-combat', {'combat.state': True, 'combat.action': True, 'input.keyboard': True}, native_combat, cold_start=True)
    def guide(exchange):
        for keys in ('ZAQ', 'Q', ''):
            exchange('instrument.guide', dict(keys=keys), dict(submitted=True, keys=keys))
    run_mock(args.executable, 'guide', {'instrument.guide': True}, guide)
    def instrument(exchange):
        for keys in ('', 'AZ', 'A', ''):
            exchange('instrument.keys', dict(keys=keys), dict(submitted=True, keys=keys))
    run_mock(args.executable, 'instrument', {'instrument.keys': True}, instrument)
    run_mock(args.executable, 'instrument-rejected', {'instrument.keys': True},
             lambda exchange: exchange('instrument.keys', dict(keys=''), error=dict(code='E_NOT_READY', message='page closed')))
    gear = {key: True for key in ('instrument.keys', 'instrument.bag', 'ui.state', 'ui.revision', 'ui.open', 'avatar.state', 'gadget.activate')}
    for mode in ('busy', 'cooldown', 'changed', 'transition', 'timeout'):
        run_mock(args.executable, 'instrument-z-' + mode, gear,
                 lambda exchange: equipment(exchange, already=True, activation=mode))
    # 每件乐器独立核对背包名称以及最终请求的图标编号，不依赖实机持有情况。
    for name, item in {'余音': 220116, '风物之诗琴': 220025, '老旧的诗琴': 220066, '镜花之琴': 220044,
                       '谐律键琴': 220129, '跃律琴': 220117, '悠可琴': 220112, '晚风圆号': 220097,
                       '绮筵之鼓': 220051, '聚聚鼓': 220111}.items():
        run_mock(args.executable, 'instrument-profile-' + name, gear,
                 lambda exchange: equipment(exchange, name=name, icon=f'UI_ItemIcon_{item}', auto_close=True))
    run_mock(args.executable, 'instrument-already', gear, lambda exchange: equipment(exchange, already=True))
    run_mock(args.executable, 'instrument-auto-close', gear, lambda exchange: equipment(exchange, auto_close=True))
    run_mock(args.executable, 'instrument-close-race', gear, lambda exchange: equipment(exchange, race=True))
    run_mock(args.executable, 'instrument-wrong-page', gear, lambda exchange: equipment(exchange, wrong_page=True))
    run_mock(args.executable, 'instrument-missing', gear, lambda exchange: equipment(exchange, missing=True))
    run_mock(args.executable, 'instrument-switch', gear, lambda exchange: equipment(exchange, leave=True))
    run_mock(args.executable, 'instrument-leave-invalid', gear, lambda exchange: equipment(exchange, leave=True, invalid=True))
    run_mock(args.executable, 'instrument-generic', gear, lambda exchange: equipment(exchange, generic=True))
    run_mock(args.executable, 'instrument-equip', gear, lambda exchange: equipment(exchange, False))
    run_mock(args.executable, 'instrument-bag-changed', gear, lambda exchange: equipment(exchange, True))
    def background_keys(exchange):
        for keys in ('AF', ''):
            exchange('instrument.keys', dict(keys=keys, background=True), dict(submitted=True, keys=keys, background=True))
        for keys in ('Q', ''):
            exchange('instrument.keys', dict(keys=keys), dict(submitted=True, keys=keys))
    music_caps = {'instrument.keys': True, 'instrument.background': True}
    run_mock(args.executable, 'instrument-bg', music_caps, background_keys)
    run_mock(args.executable, 'instrument-old', {'instrument.keys': True}, lambda exchange: None)
    run_mock(args.executable, 'instrument-wrong-mode', music_caps,
             lambda exchange: exchange('instrument.keys', dict(keys='AF', background=True), dict(submitted=True, keys='AF')))
    if args.integrated:
        run_fixture(args.executable, 'integrated', args.integrated, '--integration')
    if args.fishing:
        run_fixture(args.executable, 'fishing-panel', args.fishing, '--fishing')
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
    run_mock(args.executable, 'fish-prepare-bait', {'gathering.fishing': True, 'gathering.fishing_press': True},
             fishing_prepare_bait)
    for scenario in ('fish-transition', 'fish-scene-change', 'fish-hud', 'fish-hud-aim', 'fish-hud-mismatch', 'fish-hud-exit'):
        pond = {'gathering.pond': True, 'nav.turn': True} if scenario in ('fish-hud-aim', 'fish-hud-mismatch') else {}
        run_mock(args.executable, scenario, gather | pond | {'combat.action': True, 'gathering.fishing': True, 'gathering.fishing_press': True},
                 lambda exchange: fishing_transition(exchange, scenario))
    run_mock(args.executable, 'fish-missing', {}, lambda exchange: None)
    for scenario in ('fish-entry', 'fish-changed', 'fish-unknown'):
        run_mock(args.executable, scenario, gather, lambda exchange: fishing_entry(exchange, scenario))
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
