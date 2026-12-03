(() => {
    'use strict';

    const SVG = 'http://www.w3.org/2000/svg';
    const STORAGE_KEY = 'equinox-show-jumping.course';
    const MAX_OBSTACLES = 30;
    const TYPES = {
        vertical: { label: 'Vertical' },
    };
    const LIMITS = {
        position: [-500, 500],
        lineWidth: [2, 12],
    };
    // The rails the game has, in metres.
    const WIDTHS = [3, 4, 5];
    // The game sorts a jump by its height into five bands and a horse refuses
    // what is higher: these are the middles of the bands, in metres.
    const HEIGHTS = [
        { value: 0.5, label: 'very low' },
        { value: 0.75, label: 'low' },
        { value: 1, label: 'medium' },
        { value: 1.25, label: 'high' },
        { value: 1.5, label: 'very high' },
    ];
    const RULES = {
        timeAllowed: [5, 3600, 90],
        knockdownFaults: [0, 100, 4],
        refusalFaults: [0, 100, 4],
        refusalsToEliminate: [1, 100, 3],
        timeFaultSeconds: [0.1, 60, 4],
    };

    const $ = (id) => document.getElementById(id);
    const svg = $('arena');

    let course = emptyCourse();
    let selected = null; // 'start', 'finish', or the index of an obstacle

    function emptyCourse() {
        return {
            version: 1,
            name: 'My course',
            arena: { width: 35, length: 64 },
            start: { x: 0, y: -20, rotation: 0, width: 4 },
            finish: { x: 0, y: 20, rotation: 0, width: 4 },
            obstacles: [],
            rules: Object.fromEntries(Object.entries(RULES).map(([key, [, , standard]]) => [key, standard])),
        };
    }

    // ----- Reading a course, from a file or the storage -----

    function number(value, [low, high], standard) {
        if (typeof value !== 'number' || !Number.isFinite(value)) {
            if (standard === undefined) throw new Error('a number is missing');
            return standard;
        }
        return Math.min(high, Math.max(low, value));
    }

    // The one of the choices that is nearest to the value.
    function nearest(value, choices, standard) {
        if (typeof value !== 'number' || !Number.isFinite(value)) return standard;
        return choices.reduce((best, choice) => (Math.abs(choice - value) < Math.abs(best - value) ? choice : best));
    }

    const heightOf = (value) => nearest(value, HEIGHTS.map((height) => height.value), 1);

    function heading(value) {
        return ((number(value, [-360, 360], 0) % 360) + 360) % 360;
    }

    function line(value, label) {
        if (typeof value !== 'object' || value === null) throw new Error(`the ${label} is missing`);
        return {
            x: number(value.x, LIMITS.position, 0),
            y: number(value.y, LIMITS.position, 0),
            rotation: heading(value.rotation),
            width: number(value.width, LIMITS.lineWidth, 4),
        };
    }

    // Returns a clean course or throws an Error that says what is wrong.
    function normalise(data) {
        if (typeof data !== 'object' || data === null || data.version !== 1) throw new Error('this is not a course of version 1');
        if (!Array.isArray(data.obstacles) || data.obstacles.length > MAX_OBSTACLES) throw new Error(`a course has up to ${MAX_OBSTACLES} obstacles`);
        const rules = typeof data.rules === 'object' && data.rules !== null ? data.rules : {};
        return {
            version: 1,
            name: typeof data.name === 'string' ? data.name.slice(0, 60) : 'My course',
            // The riding arena of the game, as it was measured there: always the same.
            arena: { width: 35, length: 64 },
            start: line(data.start, 'start'),
            finish: line(data.finish, 'finish'),
            obstacles: data.obstacles.map((value, index) => {
                const type = value?.type;
                if (typeof value !== 'object' || value === null || !Object.hasOwn(TYPES, type)) {
                    throw new Error(`obstacle ${index + 1} has a type this page doesn't know`);
                }
                return {
                    type,
                    x: number(value.x, LIMITS.position, 0),
                    y: number(value.y, LIMITS.position, 0),
                    rotation: heading(value.rotation),
                    width: nearest(value.width, WIDTHS, 4),
                    height: heightOf(value.height),
                    direction: value.direction === 'both' ? 'both' : 'forward',
                };
            }),
            rules: Object.fromEntries(Object.entries(RULES).map(([key, [low, high, standard]]) => [key, number(rules[key], [low, high], standard)])),
        };
    }

    function fileName() {
        const slug = course.name.normalize('NFKD').replace(/[^A-Za-z0-9]+/g, '-').replace(/^-+|-+$/g, '').toLowerCase();
        return `${slug || 'course'}.json`;
    }

    // ----- Geometry -----

    const round = (value, step) => Math.round(value / step) * step;
    const tidy = (value) => Math.round(value * 1000) / 1000;

    function itemOf(key) {
        return typeof key === 'number' ? course.obstacles[key] : course[key];
    }

    // The way through the course: start, obstacles in their order, finish.
    function wayPoints() {
        return [course.start, ...course.obstacles, course.finish];
    }

    // ----- Drawing. The drawing is in metres; y of the course points up. -----

    function element(name, attributes = {}, parent = null) {
        const node = document.createElementNS(SVG, name);
        for (const [key, value] of Object.entries(attributes)) node.setAttribute(key, String(value));
        parent?.append(node);
        return node;
    }

    function drawItem(key, layer) {
        const item = itemOf(key);
        const isObstacle = typeof key === 'number';
        const half = item.width / 2;
        const group = element('g', {
            class: `item${selected === key ? ' selected' : ''}`,
            transform: `translate(${item.x} ${-item.y}) rotate(${item.rotation})`,
            'data-key': key,
        }, layer);
        const title = element('title', {}, group);
        title.textContent = isObstacle ? `Obstacle ${key + 1}, ${TYPES[item.type].label.toLowerCase()}, ${item.height} m` : key === 'start' ? 'Start' : 'Finish';

        element('rect', { class: 'halo', x: -half - 0.6, y: -1.4, width: item.width + 1.2, height: 2.8, rx: 0.3 }, group);
        element('rect', { class: 'hit', x: -half - 0.6, y: -1.4, width: item.width + 1.2, height: 2.8 }, group);
        if (isObstacle) {
            element('line', { class: 'rail', x1: -half, y1: 0, x2: half, y2: 0 }, group);
            for (const x of [-half, half]) element('rect', { class: 'post', x: x - 0.18, y: -0.18, width: 0.36, height: 0.36 }, group);
        } else {
            element('line', { class: 'gate', x1: -half, y1: 0, x2: half, y2: 0 }, group);
            for (const x of [-half, half]) element('circle', { class: 'post', cx: x, cy: 0, r: 0.22 }, group);
        }
        // The arrow shows the way over it; "from both sides" has one each way.
        element('path', { class: 'arrow', d: 'M0 1.1 V-1.1 M-0.35 -0.7 L0 -1.1 L0.35 -0.7' }, group);
        if (isObstacle && item.direction === 'both') element('path', { class: 'arrow', d: 'M-0.35 0.7 L0 1.1 L0.35 0.7' }, group);

        // The label stays upright whatever the heading is.
        const label = element('text', {
            class: `label${isObstacle ? '' : ' small'}`,
            transform: `translate(${half + 1} 0) rotate(${-item.rotation})`,
        }, group);
        label.textContent = isObstacle ? String(key + 1) : key === 'start' ? 'S' : 'F';

        element('circle', { class: 'turn', cx: 0, cy: -2.2, r: 0.35, 'data-turn': key }, group);
    }

    function draw() {
        const { width, length } = course.arena;
        const margin = 3;
        svg.replaceChildren();
        svg.setAttribute('viewBox', `${-width / 2 - margin} ${-length / 2 - margin} ${width + margin * 2} ${length + margin * 2}`);
        element('rect', { class: 'sand', x: -width / 2, y: -length / 2, width, height: length }, svg);
        for (let x = Math.ceil(-width / 2); x <= width / 2; x++) {
            element('line', { class: `grid${x % 5 === 0 ? ' major' : ''}`, x1: x, y1: -length / 2, x2: x, y2: length / 2 }, svg);
        }
        for (let y = Math.ceil(-length / 2); y <= length / 2; y++) {
            element('line', { class: `grid${y % 5 === 0 ? ' major' : ''}`, x1: -width / 2, y1: y, x2: width / 2, y2: y }, svg);
        }

        element('polyline', { class: 'path', points: wayPoints().map((point) => `${point.x},${-point.y}`).join(' ') }, svg);
        const layer = element('g', {}, svg);
        drawItem('start', layer);
        drawItem('finish', layer);
        course.obstacles.forEach((_, index) => drawItem(index, layer));
    }

    // ----- The panel -----

    function fill(id, value) {
        const input = $(id);
        if (document.activeElement !== input) input.value = String(value);
    }

    function showPanel() {
        fill('name', course.name);
        for (const key of Object.keys(RULES)) fill(key, course.rules[key]);

        // The fields are always there, so that the page stays as it is laid out:
        // what does not apply to what is selected is empty and can't be used.
        const item = selected === null ? null : itemOf(selected);
        const isObstacle = typeof selected === 'number';
        const set = (id, value, usable) => {
            const input = $(id);
            input.disabled = !usable;
            if (!usable) input.value = '';
            else fill(id, value);
        };
        $('selected-title').textContent = !item ? 'Nothing selected'
            : isObstacle ? `Obstacle ${selected + 1}` : selected === 'start' ? 'Start' : 'Finish';
        for (const id of ['x', 'y', 'rotation', 'width']) set(id, item?.[id], Boolean(item));
        const [low, high] = isObstacle ? [WIDTHS[0], WIDTHS.at(-1)] : LIMITS.lineWidth;
        $('width').min = String(low);
        $('width').max = String(high);
        $('width').step = isObstacle ? '1' : '0.5';
        // The height is a slider over the game's five heights. A slider is
        // never empty: without an obstacle it rests in the middle.
        const step = isObstacle ? HEIGHTS.findIndex((height) => height.value === item.height) : 2;
        $('height').disabled = !isObstacle;
        $('height').value = String(step);
        $('height').setAttribute('aria-valuetext', isObstacle ? `${HEIGHTS[step].value} m, ${HEIGHTS[step].label}` : '');
        $('height-text').textContent = isObstacle ? `${HEIGHTS[step].value} m · ${HEIGHTS[step].label}` : '';
        set('direction', item?.direction, isObstacle);
        for (const id of ['earlier', 'later', 'remove']) $(id).disabled = !isObstacle;
    }

    function say(text, isError = false) {
        const status = $('status');
        status.textContent = text;
        status.classList.toggle('error', isError);
    }

    // After every change: draw, show, and keep it for the next visit.
    function changed() {
        draw();
        showPanel();
        try {
            localStorage.setItem(STORAGE_KEY, JSON.stringify({ course }));
        } catch {
            // Storage is off or full: the course is still on the page.
        }
    }

    function select(key) {
        selected = key;
        draw();
        showPanel();
    }

    // ----- Moving and turning with the pointer -----

    function pointerPosition(event) {
        const point = new DOMPoint(event.clientX, event.clientY).matrixTransform(svg.getScreenCTM().inverse());
        return { x: point.x, y: -point.y };
    }

    let drag = null; // { key, turning, offsetX, offsetY }

    svg.addEventListener('pointerdown', (event) => {
        const turn = event.target.closest('[data-turn]');
        const group = event.target.closest('[data-key]');
        if (!group) {
            select(null);
            return;
        }
        const raw = group.dataset.key;
        const key = raw === 'start' || raw === 'finish' ? raw : Number(raw);
        const item = itemOf(key);
        const position = pointerPosition(event);
        drag = { key, turning: Boolean(turn), offsetX: item.x - position.x, offsetY: item.y - position.y };
        svg.setPointerCapture(event.pointerId);
        select(key);
        event.preventDefault();
    });

    svg.addEventListener('pointermove', (event) => {
        if (!drag) return;
        const item = itemOf(drag.key);
        const position = pointerPosition(event);
        if (drag.turning) {
            const angle = (Math.atan2(position.x - item.x, position.y - item.y) * 180) / Math.PI;
            item.rotation = heading(event.altKey ? Math.round(angle) : round(angle, 15));
        } else {
            const step = event.altKey ? 0.05 : 0.5;
            item.x = tidy(number(round(position.x + drag.offsetX, step), LIMITS.position));
            item.y = tidy(number(round(position.y + drag.offsetY, step), LIMITS.position));
        }
        changed();
    });

    for (const type of ['pointerup', 'pointercancel']) {
        svg.addEventListener(type, () => {
            drag = null;
        });
    }

    svg.addEventListener('keydown', (event) => {
        if (selected === null) return;
        const item = itemOf(selected);
        const step = event.altKey ? 0.05 : 0.5;
        const turn = event.altKey ? 1 : 15;
        const moves = { ArrowLeft: [-step, 0], ArrowRight: [step, 0], ArrowUp: [0, step], ArrowDown: [0, -step] };
        if (moves[event.key]) {
            item.x = tidy(number(item.x + moves[event.key][0], LIMITS.position));
            item.y = tidy(number(item.y + moves[event.key][1], LIMITS.position));
        } else if (event.key === 'q' || event.key === 'Q') {
            item.rotation = heading(item.rotation - turn);
        } else if (event.key === 'e' || event.key === 'E') {
            item.rotation = heading(item.rotation + turn);
        } else if ((event.key === 'Delete' || event.key === 'Backspace') && typeof selected === 'number') {
            removeSelected();
            return;
        } else {
            return;
        }
        event.preventDefault();
        changed();
    });

    // ----- The controls -----

    function removeSelected() {
        course.obstacles.splice(selected, 1);
        selected = null;
        changed();
    }

    function move(by) {
        const target = selected + by;
        if (target < 0 || target >= course.obstacles.length) return;
        const [item] = course.obstacles.splice(selected, 1);
        course.obstacles.splice(target, 0, item);
        selected = target;
        changed();
    }

    for (const button of document.querySelectorAll('[data-add]')) {
        button.addEventListener('click', () => {
            if (course.obstacles.length >= MAX_OBSTACLES) {
                say(`A course has up to ${MAX_OBSTACLES} obstacles.`, true);
                return;
            }
            // Next to the last one, so that new obstacles don't pile up.
            const previous = course.obstacles.at(-1);
            course.obstacles.push({
                type: button.dataset.add,
                x: previous ? number(previous.x + 2, LIMITS.position) : 0,
                y: previous ? number(previous.y + 2, LIMITS.position) : 0,
                rotation: previous ? previous.rotation : 0,
                width: 4,
                height: 1,
                direction: 'forward',
            });
            selected = course.obstacles.length - 1;
            changed();
            svg.focus();
        });
    }

    function onNumber(id, apply) {
        $(id).addEventListener('input', (event) => {
            const value = event.target.valueAsNumber;
            if (!Number.isFinite(value)) return;
            apply(value);
            changed();
        });
        // What was typed is replaced by what it was limited to.
        $(id).addEventListener('change', showPanel);
    }

    onNumber('x', (value) => { itemOf(selected).x = number(value, LIMITS.position); });
    onNumber('y', (value) => { itemOf(selected).y = number(value, LIMITS.position); });
    onNumber('rotation', (value) => { itemOf(selected).rotation = heading(value); });
    onNumber('width', (value) => {
        itemOf(selected).width = typeof selected === 'number' ? nearest(value, WIDTHS) : number(value, LIMITS.lineWidth);
    });
    onNumber('height', (value) => { itemOf(selected).height = HEIGHTS[number(Math.round(value), [0, HEIGHTS.length - 1])].value; });
    for (const [key, [low, high]] of Object.entries(RULES)) {
        onNumber(key, (value) => { course.rules[key] = number(value, [low, high]); });
    }

    $('direction').addEventListener('change', (event) => {
        itemOf(selected).direction = event.target.value === 'both' ? 'both' : 'forward';
        changed();
    });
    $('name').addEventListener('input', (event) => {
        course.name = event.target.value.slice(0, 60);
        changed();
    });
    $('earlier').addEventListener('click', () => move(-1));
    $('later').addEventListener('click', () => move(1));
    $('remove').addEventListener('click', removeSelected);
    $('selected').addEventListener('submit', (event) => event.preventDefault());

    $('new').addEventListener('click', () => {
        if (course.obstacles.length > 0 && !confirm('Start a new course? The one on the page is lost unless you saved it.')) return;
        course = emptyCourse();
        selected = null;
        changed();
        say('');
    });

    // What to do with a saved file of this name.
    function loadHint(name) {
        return /^[A-Za-z0-9_-]+\.json$/.test(name)
            ? `In the game it is chosen at the race board next to the arena, as "${course.name}".`
            : 'Rename the file: the mod takes names of letters, digits, - and _ only.';
    }

    $('save').addEventListener('click', async () => {
        if (course.obstacles.length === 0) {
            say('A course needs at least one obstacle.', true);
            return;
        }
        const text = `${JSON.stringify(course, null, 2)}\n`;
        // Where the browser can, the file is saved where you choose, best
        // straight into the courses folder of the mod; the browser offers
        // that folder again the next time.
        if ('showSaveFilePicker' in window) {
            try {
                const handle = await window.showSaveFilePicker({
                    id: 'courses',
                    suggestedName: fileName(),
                    types: [{ description: 'Course', accept: { 'application/json': ['.json'] } }],
                });
                const writable = await handle.createWritable();
                await writable.write(text);
                await writable.close();
                say(`Saved as ${handle.name}. ${loadHint(handle.name)}`);
                return;
            } catch (error) {
                if (error.name === 'AbortError') return;
                // Not allowed here: saved as a download instead.
            }
        }
        const url = URL.createObjectURL(new Blob([text], { type: 'application/json' }));
        const link = document.createElement('a');
        link.href = url;
        link.download = fileName();
        link.click();
        URL.revokeObjectURL(url);
        say('');
    });

    $('open').addEventListener('click', () => $('file').click());
    $('file').addEventListener('change', async (event) => {
        const [file] = event.target.files;
        event.target.value = '';
        if (!file) return;
        try {
            if (file.size > 1024 * 1024) throw new Error('the file is too large for a course');
            course = normalise(JSON.parse(await file.text()));
            selected = null;
            changed();
            say(`Opened ${file.name}.`);
        } catch (error) {
            say(`${file.name} can't be opened: ${error instanceof SyntaxError ? 'it is not JSON' : error.message}.`, true);
        }
    });

    // ----- Start: the course of the last visit, if there is one -----

    try {
        const stored = JSON.parse(localStorage.getItem(STORAGE_KEY) ?? 'null');
        if (stored) course = normalise(stored.course);
    } catch {
        course = emptyCourse();
    }
    changed();
})();
