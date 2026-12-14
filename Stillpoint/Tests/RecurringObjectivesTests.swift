// Run from the workspace root:
// swiftc -module-cache-path /tmp/stillpoint-test-modules "Stillpoint/Tests/RecurringObjectivesTests.swift" -o /tmp/stillpoint-objective-tests
// /tmp/stillpoint-objective-tests Stillpoint/Resources/index.html
import AppKit
import WebKit

@MainActor
final class ObjectiveTests: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private let html: String
    private var index = 0
    private var savedState: String?
    private let helpers = #"""
    document.documentElement.classList.add('native-app');
    const state = () => JSON.parse(localStorage.getItem('stillpoint-v1'));
    const assert = (condition, message) => { if (!condition) throw new Error(message); };
    const click = selector => { const element = document.querySelector(selector); assert(element, 'Missing control: ' + selector); element.click(); };
    const day = value => { window.__setTestNow(value); window.dispatchEvent(new Event('focus')); };
    const edit = id => click(`[data-action="edit"][data-id="${id}"]`);
    const complete = id => click(`#today-list-home [data-today-action="done"][data-id="${id}"]`);
    const select = id => click(`#today-list-home [data-home-objective-row][data-id="${id}"]`);
    """#
    private let cases: [(name: String, seed: String?, now: String, script: String)] = [
        ("Countdown display accepts and validates minutes", #"{"objectives":[{"id":"a","title":"First","priority":1}],"todayPlan":{"date":"2026-12-10","ids":["a"]}}"#, "2026-12-10T17:00:00Z", #"""
        select('a'); click('#mode-countdown'); const input=document.getElementById('countdown-minutes');
        input.value='90'; input.dispatchEvent(new Event('input',{bubbles:true}));
        assert(document.getElementById('countdown-hours').textContent==='01' && input.value==='30', 'Display converts 90 minutes to 01:30:00');
        click('#timer-toggle'); assert(new Date(state().focusTimer.endAt)-new Date(state().focusTimer.startedAt)===5400000, 'Start uses entered total minutes');
        click('#countdown-reset'); assert(!input.readOnly, 'Reset enables editing');
        input.value='1441'; input.dispatchEvent(new Event('input',{bubbles:true})); click('#timer-toggle'); assert(!state().focusTimer, 'Reject durations beyond 24 hours');
        return JSON.stringify(state());
        """#),
        ("Countdown pauses, resumes and logs at its deadline", #"{"objectives":[{"id":"a","title":"First","priority":1},{"id":"b","title":"Second","priority":2}],"todayPlan":{"date":"2026-12-10","ids":["a","b"]}}"#, "2026-12-10T17:00:00Z", #"""
        const alarms=[]; window.webkit={messageHandlers:{timerAlarm:{postMessage:payload=>alarms.push(payload)}}};
        select('a'); click('#mode-countdown'); document.getElementById('countdown-minutes').value='2'; document.getElementById('countdown-minutes').dispatchEvent(new Event('input',{bubbles:true})); click('#timer-toggle');
        assert(state().focusTimer.mode === 'countdown' && alarms.length === 1 && alarms[0].deadline, 'Starting schedules an alarm');
        assert(document.getElementById('countdown-minutes').readOnly && document.getElementById('countdown-display').contains(document.getElementById('countdown-minutes')), 'Running display contains a read-only minutes field');
        window.__setTestNow('2026-12-10T17:00:30Z'); click('#timer-toggle');
        assert(state().countdown.remainingSeconds === 90 && state().sessions[0].seconds === 30, 'Pause logs elapsed time and keeps remaining time');
        assert(document.getElementById('countdown-minutes').readOnly, 'Paused countdown cannot be edited');
        assert(alarms.length === 2 && !alarms[1].deadline && alarms[1].id === alarms[0].id, 'Pause cancels its alarm');
        window.__setTestNow('2026-12-10T17:01:00Z'); click('#timer-toggle'); assert(alarms.length === 3 && alarms[2].id !== alarms[0].id, 'Resume schedules a new alarm');
        day('2026-12-10T17:03:00Z');
        assert(!state().focusTimer && state().countdown.finished && state().sessions.reduce((n,s)=>n+s.seconds,0) === 120, 'Deadline logs only the set duration once');
        assert(document.getElementById('estimate-label').textContent.includes('Timer finished'), 'Show completion');
        assert(alarms.length === 3, 'Finishing does not cancel the alarm at its deadline');
        click('#countdown-reset'); assert(!state().countdown && !document.getElementById('countdown-minutes').readOnly, 'Reset clears the finished timer and enables editing');
        click('#timer-toggle'); window.__setTestNow('2026-12-10T17:03:20Z'); select('b');
        assert(!state().focusTimer && !state().countdown && alarms.length === 5 && !alarms[4].deadline, 'Switching tasks saves time and cancels countdown');
        return JSON.stringify(state());
        """#),
        ("Countdown survives reopening and crosses midnight", #"{"objectives":[{"id":"a","title":"First","priority":1}],"todayPlan":{"date":"2026-12-10","ids":["a"]}}"#, "2026-12-10T23:59:00-05:00", #"""
        select('a'); click('#mode-countdown'); document.getElementById('countdown-minutes').value='2'; document.getElementById('countdown-minutes').dispatchEvent(new Event('input',{bubbles:true})); click('#timer-toggle');
        return JSON.stringify(state());
        """#),
        ("Countdown reconciles after reopening", nil, "2026-12-11T00:02:00-05:00", #"""
        assert(!state().focusTimer && state().countdown.finished, 'Expired countdown is completed after reopen');
        document.getElementById('countdown-minutes').dispatchEvent(new FocusEvent('focus')); assert(document.getElementById('countdown-minutes').value === '2', 'Restore configured duration after reopening'); document.getElementById('countdown-minutes').dispatchEvent(new FocusEvent('blur'));
        assert(state().sessions.reduce((n,s)=>n+s.seconds,0)===120 && state().sessions.length===2, 'Count exact duration split across midnight');
        assert(state().todayPlan.ids.length === 0, 'New day remains manually planned');
        return JSON.stringify(state());
        """#),
        ("Goal totals follow task history on reassignment", #"{"objectiveHistoryVersion":2,"goals":[{"id":"a","title":"Goal A"},{"id":"b","title":"Goal B"}],"objectives":[{"id":"daily","title":"Daily","priority":1,"goalId":"a","repeatDaily":true}],"completedObjectives":[{"id":"daily","title":"Daily","goalId":"a","repeatDaily":true,"completionId":"d1","completedAt":"2026-12-09T17:00:00Z"},{"id":"once","title":"Once","goalId":"a","completionId":"o1","completedAt":"2026-12-09T18:00:00Z"}],"completedTasks":[{"objectiveId":"daily","completionId":"d1","date":"2026-12-09T17:00:00Z"},{"objectiveId":"once","completionId":"o1","date":"2026-12-09T18:00:00Z"}],"sessions":[{"objectiveId":"daily","date":"2026-12-09T16:00:00Z","seconds":5400},{"objectiveId":"once","date":"2026-12-09T17:00:00Z","seconds":1800}],"todayPlan":{"date":"2026-12-10","ids":["daily"]}}"#, "2026-12-10T17:00:00Z", #"""
        click('[data-goal-select="a"]'); const summary = () => document.getElementById('goal-summary').textContent;
        assert(summary().includes('2 task completions') && summary().includes('2 hrs focused'), 'Count completions and all associated time');
        edit('daily'); document.getElementById('objective-goal').value='b'; click('#save-modal');
        assert(summary().includes('1 task completion') && summary().includes('30 mins focused'), 'Previous goal loses reassigned history');
        click('[data-goal-select="b"]'); assert(summary().includes('1 task completion') && summary().includes('1 hr 30 mins focused'), 'New goal gains all history');
        assert(state().completedObjectives.find(o=>o.id==='daily').goalId === 'b', 'Completed records follow the task');
        click('#toggle-completed'); click('[data-action="restore"][data-id="d1"]');
        assert(summary().includes('0 task completions') && summary().includes('1 hr 30 mins focused'), 'Undo removes completion but preserves logged hours');
        const transfer=new DataTransfer(), row=document.querySelector('[data-master-row][data-id="daily"]'), target=document.querySelector('[data-goal-select="a"]');
        row.dispatchEvent(new DragEvent('dragstart',{bubbles:true,dataTransfer:transfer})); target.dispatchEvent(new DragEvent('drop',{bubbles:true,cancelable:true,dataTransfer:transfer}));
        assert(summary().includes('1 task completion') && summary().includes('2 hrs focused'), 'Drag moves historical hours too');
        click('[data-action="delete"][data-id="daily"]'); assert(summary().includes('2 hrs focused'), 'Deleting a task preserves goal time history');
        return JSON.stringify(state());
        """#),
        ("Goal totals survive reopening", nil, "2026-12-10T17:00:00Z", #"""
        click('[data-goal-select="a"]'); assert(document.getElementById('goal-summary').textContent.includes('2 hrs focused'), 'Deleted task time survives reopening');
        return JSON.stringify(state());
        """#),
        ("Filter recurring tasks without changing today or goals", #"{"goals":[{"id":"goal","title":"Goal"}],"objectives":[{"id":"daily","title":"Daily task","priority":1,"repeatDaily":true,"goalId":"goal"},{"id":"once","title":"One-time task","priority":2,"goalId":"goal"}],"todayPlan":{"date":"2026-12-10","ids":["daily"]}}"#, "2026-12-10T17:00:00Z", #"""
        click('[data-view="objectives"]'); click('#toggle-daily-filter');
        assert(!document.querySelector('#obj-list-page [data-id="daily"]') && document.querySelector('#obj-list-page [data-id="once"]'), 'Filter hides daily task only');
        assert(document.querySelector('#today-list-page [data-id="daily"]') && document.querySelector('#today-list-home [data-id="daily"]'), 'Today lists remain unchanged');
        assert(document.getElementById('toggle-daily-filter').getAttribute('aria-pressed') === 'true', 'Expose filter state');
        click('[data-goal-select="goal"]'); assert(!document.querySelector('#obj-list-page [data-id="daily"]'), 'Filter applies within a goal');
        assert(state().objectives.length === 2 && state().todayPlan.ids.includes('daily'), 'Filter changes no tasks or plans');
        complete('daily'); click('#toggle-completed'); assert(!document.querySelector('#obj-list-page .archived'), 'Filter also hides daily completion records');
        return JSON.stringify(state());
        """#),
        ("Filter persists and recurring tasks remain manually plannable", nil, "2026-12-11T17:00:00Z", #"""
        assert(state().hideDailyTasks && !document.querySelector('#obj-list-page [data-id="daily"]'), 'Filter survives reopening');
        assert(state().todayPlan.ids.length === 0 && state().objectives.some(o=>o.id === 'daily'), 'Daily task remains available without auto-planning');
        click('#toggle-daily-filter'); assert(document.querySelector('#obj-list-page [data-id="daily"]'), 'Show restores daily tasks');
        click('[data-action="add-today"][data-id="daily"]'); assert(state().todayPlan.ids.includes('daily'), 'Manually add recurring task');
        click('#add-objective-page'); document.getElementById('ot').value='New recurring'; click('#objective-repeat'); click('#save-modal');
        const created = state().objectives.find(o=>o.title === 'New recurring'); assert(created.repeatDaily && !state().todayPlan.ids.includes(created.id), 'Creating a recurring task in the task list does not auto-plan');
        return JSON.stringify(state());
        """#),
        ("Goals and tasks lists scroll independently", #"{"objectives":[{"id":"t1","title":"Task 1","priority":1},{"id":"t2","title":"Task 2","priority":2},{"id":"t3","title":"Task 3","priority":3},{"id":"t4","title":"Task 4","priority":4},{"id":"t5","title":"Task 5","priority":5},{"id":"t6","title":"Task 6","priority":6},{"id":"t7","title":"Task 7","priority":7},{"id":"t8","title":"Task 8","priority":8},{"id":"t9","title":"Task 9","priority":9},{"id":"t10","title":"Task 10","priority":10},{"id":"t11","title":"Task 11","priority":11},{"id":"t12","title":"Task 12","priority":12},{"id":"t13","title":"Task 13","priority":13},{"id":"t14","title":"Task 14","priority":14}],"goals":[{"id":"g1","title":"Goal 1"},{"id":"g2","title":"Goal 2"},{"id":"g3","title":"Goal 3"},{"id":"g4","title":"Goal 4"},{"id":"g5","title":"Goal 5"},{"id":"g6","title":"Goal 6"},{"id":"g7","title":"Goal 7"},{"id":"g8","title":"Goal 8"},{"id":"g9","title":"Goal 9"},{"id":"g10","title":"Goal 10"},{"id":"g11","title":"Goal 11"},{"id":"g12","title":"Goal 12"}],"todayPlan":{"date":"2026-12-10","ids":["t1","t2","t3","t4","t5","t6","t7","t8","t9","t10","t11","t12","t13","t14"]}}"#, "2026-12-10T17:00:00Z", #"""
        click('[data-view="objectives"]');
        const main = document.querySelector('main');
        for (const id of ['today-list-page','goal-items','obj-list-page']) {
          const list = document.getElementById(id);
          assert(getComputedStyle(list).overflowY === 'auto' && list.scrollHeight > list.clientHeight, id + ' has independent scrolling');
          list.scrollTop = list.scrollHeight; assert(list.scrollTop > 0, id + ' can scroll');
        }
        assert(main.scrollHeight <= main.clientHeight + 1, 'Goals and tasks controls fit: ' + main.scrollHeight + '/' + main.clientHeight + ' board ' + document.querySelector('.objective-board').getBoundingClientRect().height + ' page ' + document.getElementById('objectives-page').getBoundingClientRect().height + ' rectangles ' + [...document.querySelectorAll('.objective-board > .card, .goals-layout, .goals-sidebar, .goal-detail, .goal-task-details, #obj-list-page')].map(x=>x.className+':'+Math.round(x.getBoundingClientRect().top)+','+Math.round(x.getBoundingClientRect().height)+','+x.scrollHeight).join('|'));
        return JSON.stringify(state());
        """#),
        ("Penalties reduce focus totals and keep a separate count", #"{"objectives":[{"id":"a","title":"First","priority":1}],"todayPlan":{"date":"2026-12-10","ids":["a"]},"sessions":[{"date":"2026-12-10T16:00:00Z","objectiveId":"a","seconds":3600}]}"#, "2026-12-10T17:00:00Z", #"""
        assert(document.getElementById('today-hours').textContent === '1.0', 'Initial time is shown');
        const last = document.getElementById('last-log').textContent;
        click('#add-penalty');
        assert(document.getElementById('today-hours').textContent === '0.5' && document.getElementById('week-hours').textContent === '0.5', 'Penalty reduces daily and weekly totals');
        assert(document.getElementById('penalty-count').textContent.includes('1 penalty today · 1 total'), 'Penalty is counted');
        assert(state().sessions[0].seconds === 3600 && document.getElementById('last-log').textContent === last, 'Task logs and last log stay unchanged');
        click('#add-penalty'); click('#add-penalty');
        assert(document.getElementById('today-hours').textContent === '0.0', 'Displayed hours have a zero floor');
        document.getElementById('add-penalty').dispatchEvent(new MouseEvent('click', {bubbles:true, altKey:true})); assert(state().penalties.length === 2, 'Option-click removes latest penalty');
        return JSON.stringify(state());
        """#),
        ("Penalty history persists across days", nil, "2026-12-11T17:00:00Z", #"""
        assert(state().penalties.length === 2 && document.getElementById('penalty-count').textContent.includes('0 penalties today · 2 total'), 'Count persists and today resets');
        document.getElementById('add-penalty').dispatchEvent(new MouseEvent('click', {bubbles:true, altKey:true})); assert(state().penalties.length === 2, 'Option-click cannot remove a previous day penalty');
        return JSON.stringify(state());
        """#),
        ("Goals organize existing tasks without changing daily history", #"{"objectives":[{"id":"a","title":"First","priority":1},{"id":"b","title":"Second","priority":2}],"todayPlan":{"date":"2026-12-10","ids":["a","b"]}}"#, "2026-12-10T17:00:00Z", #"""
        click('[data-goal-select="unassigned"]');
        assert(document.querySelectorAll('#obj-list-page [data-master-row]').length === 2, 'Existing tasks begin unassigned');
        click('#add-goal'); document.getElementById('goal-title').value = 'Launch website'; document.getElementById('goal-description').value = 'Publish my work'; click('#save-modal');
        const goal = state().goals[0]; assert(goal.title === 'Launch website', 'Goal is created');
        click('#add-objective-page'); document.getElementById('ot').value = 'Write copy'; click('#save-modal');
        const created = state().objectives.find(o => o.title === 'Write copy'); assert(created.goalId === goal.id, 'Task created inside goal is assigned');
        assert(!state().todayPlan.ids.includes(created.id), 'Creating task in goal does not alter today plan');
        click('[data-goal-select="unassigned"]');
        const transfer = new DataTransfer(), row = document.querySelector('[data-master-row][data-id="a"]'), target = document.querySelector(`[data-goal-select="${goal.id}"]`);
        row.dispatchEvent(new DragEvent('dragstart', {bubbles:true, dataTransfer:transfer}));
        target.dispatchEvent(new DragEvent('drop', {bubbles:true, cancelable:true, dataTransfer:transfer}));
        assert(state().objectives.find(o=>o.id==='a').goalId === goal.id, 'Drag assigns an existing task');
        assert(state().todayPlan.ids.join(',') === 'a,b', 'Assignment preserves the daily plan');
        click('[data-goal-select="unassigned"]'); edit('b'); document.getElementById('objective-goal').value = goal.id; click('#save-modal');
        assert(state().objectives.find(o=>o.id==='b').goalId === goal.id, 'Task editor can assign a goal');
        complete('a'); assert(state().completedObjectives[0].goalId === goal.id, 'Completion retains goal association');
        assert(!state().goals[0].completedAt, 'Tasks do not automatically complete a goal');
        click(`[data-goal-select="${goal.id}"]`); click('[data-goal-action="complete"]'); assert(state().goals[0].completedAt, 'Goal can be completed explicitly');
        click('[data-goal-action="complete"]'); assert(!state().goals[0].completedAt, 'Goal can be reopened');
        click('[data-goal-action="delete"]'); click('#save-modal');
        assert(state().goals.length === 0 && state().objectives.every(o=>!o.goalId), 'Deleting a goal unassigns active tasks');
        assert(state().completedObjectives.length === 1 && !state().completedObjectives[0].goalId, 'Deleting a goal preserves completed history');
        assert(state().todayPlan.ids.join(',') === 'a,b', 'Deleting a goal preserves today plan');
        return JSON.stringify(state());
        """#),
        ("Timer, estimate, and last added log", #"{"objectives":[{"id":"a","title":"First","priority":1},{"id":"b","title":"Second","priority":2}],"todayPlan":{"date":"2026-12-10","ids":["a","b"]}}"#, "2026-12-10T17:00:00Z", #"""
        edit('a'); document.getElementById('objective-estimate').value = '60'; click('#save-modal');
        assert(state().objectives[0].estimateMinutes === 60, 'Estimate is saved');
        select('a'); click('#timer-toggle');
        assert(state().focusTimer.objectiveId === 'a', 'Running timer persists');
        window.__setTestNow('2026-12-10T17:30:00Z'); click('#timer-toggle');
        assert(state().sessions.length === 1 && state().sessions[0].seconds === 1800, 'Pause logs elapsed time once');
        assert(document.getElementById('estimate-label').textContent.includes('30 mins / 1 hr'), 'Estimate progress includes logged time');
        assert(document.getElementById('last-log').textContent.includes('First · just now'), 'Global last log shows objective and time');
        click('#minus-30'); assert(document.getElementById('last-log').textContent.includes('First'), 'Removing time preserves when a log was last added');
        select('b'); click('#plus-30'); assert(document.getElementById('last-log').textContent.includes('Second'), 'Manual log updates global indicator');
        select('a'); click('#timer-toggle'); window.__setTestNow('2026-12-10T17:40:00Z'); select('b');
        assert(!state().focusTimer && state().sessions.some(s => s.objectiveId === 'a' && s.seconds === 600), 'Switching tasks saves and pauses timer');
        click('#timer-toggle'); return JSON.stringify(state());
        """#),
        ("Timer survives reload and splits at midnight", nil, "2026-12-10T23:50:00-05:00", #"""
        assert(state().focusTimer && state().focusTimer.objectiveId === 'b', 'Timer survives reload');
        day('2026-12-11T00:10:00-05:00');
        assert(!state().focusTimer, 'Day change pauses timer');
        const dayKey = value => new Date(value).toLocaleDateString('en-CA');
        const entries = state().sessions.filter(s => s.objectiveId === 'b');
        assert(entries.some(s => s.seconds === 600 && dayKey(s.date) === '2026-12-11'), 'Time after midnight is logged on new day');
        assert(entries.some(s => s.seconds > 600 && dayKey(s.date) === '2026-12-10'), 'Time before midnight is logged on previous day');
        return JSON.stringify(state());
        """#),
        ("Home creation, ordering, completion and undo", #"{"objectives":[{"id":"a","title":"First","priority":1},{"id":"b","title":"Second","priority":2}],"todayPlan":{"date":"2026-12-10","ids":["a","b"]}}"#, "2026-12-10T17:00:00Z", #"""
        click('#add-objective-home'); document.getElementById('ot').value = 'New from home'; click('#save-modal');
        const added = state().objectives.find(o => o.title === 'New from home');
        assert(added && state().todayPlan.ids.includes(added.id), 'Home creation adds to both lists');
        click(`[data-home-move="up"][data-id="${added.id}"]`);
        assert(state().todayPlan.ids.join(',') === `a,${added.id},b`, 'Keyboard controls save today order');
        const rows = () => [...document.querySelectorAll('#today-list-home > [data-today-row]')].map(row => row.dataset.id);
        assert(rows().join(',') === `a,${added.id},b`, 'Home reflects saved order');
        const home = document.getElementById('today-list-home'), first = home.querySelector('[data-id="a"]'), last = home.querySelector('[data-id="b"]');
        const transfer = new DataTransfer();
        last.dispatchEvent(new DragEvent('dragstart', {bubbles:true, dataTransfer:transfer}));
        home.dispatchEvent(new DragEvent('dragover', {bubbles:true, cancelable:true, dataTransfer:transfer, clientY:first.getBoundingClientRect().top}));
        assert(rows().join(',') === `b,a,${added.id}`, 'Dragging previews the insertion position');
        home.dispatchEvent(new DragEvent('drop', {bubbles:true, cancelable:true, dataTransfer:transfer}));
        assert(state().todayPlan.ids.join(',') === `b,a,${added.id}`, 'Dropping persists the previewed order');
        complete(added.id);
        assert(!rows().includes(added.id), 'Completed objective leaves active rows');
        assert(document.getElementById('home-completed-list').hidden, 'Completed list starts collapsed');
        click('#home-completed-toggle');
        assert(!document.getElementById('home-completed-list').hidden, 'Disclosure reveals completed rows');
        click(`#home-completed-list [data-today-action="undo"][data-id="${added.id}"]`);
        assert(rows().includes(added.id) && state().objectives.some(o => o.id === added.id), 'Undo restores the active objective');
        return JSON.stringify(state());
        """#),
        ("Recurring completions, daily hours, midnight and duplicate prevention", #"{"objectives":[{"id":"notes","title":"Write notes on Deep Work","detail":"Read and reflect","priority":1}],"todayPlan":{"date":"2026-12-10","ids":[]}}"#, "2026-12-10T17:00:00Z", #"""
        edit('notes');
        assert(!document.getElementById('objective-repeat').checked, 'Existing objectives start as one-time');
        assert(document.getElementById('objective-repeat').role === 'switch' && getComputedStyle(document.getElementById('objective-repeat')).width === '34px', 'Render an accessible toggle in native appearance');
        click('#objective-repeat'); click('#save-modal');
        assert(state().objectives[0].repeatDaily, 'Toggle must persist');
        assert(!state().todayPlan.ids.includes('notes'), 'Enabling recurrence does not add it to today');
        click('[data-action="add-today"][data-id="notes"]');
        select('notes'); click('#plus-30'); click('#plus-30');
        const doneButton = document.querySelector('#today-list-home [data-today-action="done"]');
        complete('notes'); doneButton.click();
        assert(state().objectives.length === 1, 'Recurring template stays active');
        assert(state().completedObjectives.length === 1 && state().completedTasks.length === 1, 'Save completion in both histories');
        assert(document.querySelector('#today-list-home .finished'), 'Show done for the rest of today');
        click('#toggle-completed');
        assert(document.getElementById('obj-list-page').textContent.includes('1.0 hrs logged'), 'Show completed hours');
        assert(document.getElementById('obj-list-page').textContent.includes('2026'), 'Show completion date');
        click('#plus-30');
        assert(document.getElementById('obj-list-page').textContent.includes('1.5 hrs logged'), 'Same-day corrections update completed hours');
        day('2026-12-11T17:00:00Z');
        assert(state().todayPlan.date === '2026-12-11' && !state().todayPlan.ids.includes('notes'), 'Recurring task waits to be added to the next day');
        click('#toggle-completed'); click('[data-action="add-today"][data-id="notes"]'); click('#toggle-completed');
        assert(!document.querySelector('#today-list-home .finished'), 'Next day starts incomplete');
        assert(document.getElementById('tasks-today').textContent === '0', 'Daily count resets');
        select('notes'); click('#plus-30'); complete('notes');
        assert(state().completedObjectives.length === 2 && state().completedTasks.length === 2, 'Separate entry per day');
        const entries = [...document.querySelectorAll('#obj-list-page .task-time-summary')].map(e => e.textContent);
        assert(entries.some(s => s.includes('0.5 hrs')) && entries.some(s => s.includes('1.5 hrs')), 'Do not mix hours across days');
        assert(new Set(state().completedObjectives.map(x => x.completionId)).size === 2, 'Completion identities are unique');
        return JSON.stringify(state());
        """#),
        ("Reload, undo a specific occurrence, stop recurrence", nil, "2026-12-11T17:00:00Z", #"""
        assert(state().objectives.length === 1 && state().completedObjectives.length === 2, 'Reload preserves active recurring objective and history');
        assert(document.querySelector('#today-list-home .finished'), 'Reload preserves today completion');
        click('#toggle-completed');
        const old = state().completedObjectives.find(x => x.completedAt.startsWith('2026-12-10'));
        click(`[data-action="restore"][data-id="${old.completionId}"]`);
        assert(state().completedObjectives.length === 1 && state().completedTasks.length === 1, 'Undo only the requested occurrence');
        assert(state().objectives.length === 1, 'Undo never duplicates active template');
        assert(document.querySelector('#today-list-home .finished'), 'Undo yesterday does not undo today');
        click('#today-list-home [data-today-action="undo"]');
        assert(state().completedObjectives.length === 0 && state().completedTasks.length === 0, 'Undo today clears its two records');
        assert(state().sessions.length === 4, 'Undo keeps focus time');
        edit('notes'); assert(document.getElementById('objective-repeat').checked, 'Editing preserves the toggle');
        click('#objective-repeat'); click('#save-modal');
        day('2026-12-12T17:00:00Z');
        assert(state().todayPlan.ids.length === 0 && !state().objectives[0].repeatDaily, 'Disabled recurrence does not return tomorrow');
        return JSON.stringify(state());
        """#),
        ("Legacy completion migration and one-time hours", #"{"objectives":[{"id":"legacy","title":"Old task","priority":1},{"id":"once","title":"One-time task","priority":2}],"completedTasks":[{"objectiveId":"legacy","title":"Old task","date":"2026-12-09T17:00:00Z"}],"sessions":[{"objectiveId":"legacy","date":"2026-12-09T16:00:00Z","seconds":3600},{"objectiveId":"once","date":"2026-12-09T17:00:00Z","seconds":1800}],"todayPlan":{"date":"2026-12-10","ids":["once"]}}"#, "2026-12-10T17:00:00Z", #"""
        assert(state().completedObjectives.length === 1 && state().objectives.length === 1, 'Migrate legacy completion');
        assert(state().completedTasks[0].completionId === state().completedObjectives[0].completionId, 'Link legacy daily history');
        select('once'); click('#plus-30'); complete('once');
        assert(state().objectives.length === 0, 'One-time task leaves active list');
        click('#toggle-completed');
        assert([...document.querySelectorAll('#obj-list-page .task-time-summary')].every(e => e.textContent.includes('1.0 hrs')), 'One-time hours include previous days');
        const old = state().completedObjectives.find(x => x.id === 'legacy');
        click(`[data-action="restore"][data-id="${old.completionId}"]`);
        assert(state().objectives.some(x => x.id === 'legacy') && !state().completedTasks.some(x => x.objectiveId === 'legacy'), 'Legacy restore removes matching daily completion');
        day('2026-12-11T17:00:00Z');
        assert(state().todayPlan.ids.length === 0, 'One-time objectives do not recur');
        return JSON.stringify(state());
        """#),
        ("Turn off recurrence after completion and preserve history", #"{"objectives":[{"id":"notes","title":"Daily notes","priority":1,"repeatDaily":true}],"todayPlan":null}"#, "2026-12-10T17:00:00Z", #"""
        click('[data-action="add-today"][data-id="notes"]'); select('notes'); click('#plus-30'); complete('notes');
        edit('notes'); click('#objective-repeat'); click('#save-modal');
        assert(state().objectives.length === 0, 'A completed task finishes when recurrence is turned off');
        assert(state().completedObjectives.length === 1, 'Turning off preserves completion');
        click('#toggle-completed');
        assert(document.getElementById('obj-list-page').textContent.includes('0.5 hrs logged'), 'Turning off preserves daily hours');
        const completion = state().completedObjectives[0];
        click(`[data-action="restore"][data-id="${completion.completionId}"]`);
        assert(!state().objectives[0].repeatDaily, 'Restore respects recurrence being turned off');
        day('2026-12-11T17:00:00Z');
        assert(state().todayPlan.ids.length === 0, 'No recurrence after turning off');
        return JSON.stringify(state());
        """#),
        ("Reopen after multiple days away, skip missed days, delete recurrence", #"{"objectives":[{"id":"notes","title":"Daily notes","priority":2,"repeatDaily":true},{"id":"first","title":"Higher priority","priority":1,"repeatDaily":true}],"todayPlan":{"date":"2026-12-07","ids":["old"]},"selectedObjectiveId":"old","completedObjectives":[{"id":"notes","title":"Daily notes","repeatDaily":true,"priority":2,"completedAt":"2026-12-07T17:00:00Z"}],"completedTasks":[{"objectiveId":"notes","title":"Daily notes","date":"2026-12-07T17:00:00Z"}],"sessions":[{"objectiveId":"notes","date":"2026-12-07T17:00:00Z","seconds":3600}]}"#, "2026-12-10T17:00:00Z", #"""
        assert(state().todayPlan.ids.length === 0, 'Reopen leaves recurring tasks out of the plan');
        assert(state().selectedObjectiveId === null, 'Clear stale selection on new day');
        assert(state().completedObjectives.length === 1, 'Do not fabricate missed completions');
        click('[data-action="delete"][data-id="notes"]');
        assert(state().completedObjectives.length === 1 && state().sessions.length === 1, 'Deleting recurrence keeps history and time');
        day('2026-12-11T17:00:00Z');
        assert(state().todayPlan.ids.length === 0, 'Recurring tasks are not automatically added');
        return JSON.stringify(state());
        """#),
        ("Disable recurrence with earlier completed history", #"{"objectiveHistoryVersion":2,"objectives":[{"id":"notes","title":"Daily notes","priority":1,"repeatDaily":true}],"todayPlan":{"date":"2026-12-10","ids":["notes"]},"completedObjectives":[{"id":"notes","title":"Daily notes","priority":1,"repeatDaily":true,"completionId":"yesterday","completedAt":"2026-12-09T17:00:00Z"}],"completedTasks":[{"completionId":"yesterday","objectiveId":"notes","title":"Daily notes","date":"2026-12-09T17:00:00Z"}]}"#, "2026-12-10T17:00:00Z", #"""
        edit('notes'); click('#objective-repeat'); click('#save-modal');
        assert(state().objectives.length === 1 && !state().objectives[0].repeatDaily, 'An incomplete objective remains active when recurrence is disabled');
        assert(state().completedObjectives.length === 1, 'Keep earlier completion history');
        return JSON.stringify(state());
        """#),
        ("Reload a one-time objective that has earlier recurring history", nil, "2026-12-10T17:00:00Z", #"""
        assert(state().objectives.length === 1 && !state().objectives[0].repeatDaily, 'Reload must not archive an active task because of its past recurring completions');
        assert(state().completedObjectives.length === 1, 'Reload preserves historical entries');
        assert(!document.querySelector('#today-list-home .finished'), 'Today remains incomplete');
        return JSON.stringify(state());
        """#)
    ]

    init(html: String) {
        self.html = html
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 800), configuration: configuration)
        super.init()
        webView.navigationDelegate = self
    }

    func run() {
        guard index < cases.count else { print("All \(cases.count) WebKit objective tests passed."); exit(0) }
        let test = cases[index]
        let seed = test.seed ?? savedState ?? "{}"
        let encodedSeed = String(data: try! JSONEncoder().encode(seed), encoding: .utf8)!
        let bootstrap = """
        localStorage.setItem('stillpoint-v1', \(encodedSeed));
        const RealDate = Date;
        let testNow = new RealDate('\(test.now)').getTime();
        window.__setTestNow = value => { testNow = new RealDate(value).getTime(); };
        window.Date = class extends RealDate {
          constructor(...args) { super(...(args.length ? args : [testNow])); }
          static now() { return testNow; }
        };
        """
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source: bootstrap, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView.loadHTMLString(html, baseURL: URL(string: "http://localhost")!)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let test = cases[index]
        webView.evaluateJavaScript("(() => {\n" + helpers + "\n" + test.script + "\n})()") { result, error in
            if let error { print("FAIL: \(test.name): \(error)"); exit(1) }
            print("PASS: \(test.name)")
            self.savedState = result as? String
            self.index += 1
            self.run()
        }
    }
}

try MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let html = try String(contentsOfFile: CommandLine.arguments.dropFirst().first ?? "Stillpoint/Resources/index.html", encoding: .utf8)
    let tests = ObjectiveTests(html: html)
    tests.run()
    DispatchQueue.main.asyncAfter(deadline: .now() + 45) { print("FAIL: WebKit test timed out"); exit(1) }
    withExtendedLifetime(tests) { app.run() }
}
