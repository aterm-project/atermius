import { gsap } from 'gsap';
import { ScrollTrigger } from 'gsap/ScrollTrigger';
import { mountTerminalReplay } from './mcp-terminal';
import { magneticSnap } from './scroll-snap';

interface DemoLayout {
  wide: boolean;
  pin: boolean;
  scroller?: HTMLDialogElement;
}

export function mountMcpDemo(page: HTMLElement, animated: boolean) {
  const demo = page.querySelector<HTMLElement>('[data-mcp-demo]');
  if (!demo) return;

  const stage = demo.querySelector<HTMLElement>('[data-mcp-stage]')!;
  const inline = demo.querySelector<HTMLElement>('[data-mcp-inline]')!;
  const theater = demo.querySelector<HTMLDialogElement>('[data-mcp-theater]')!;
  const fullscreen = stage.querySelector<HTMLButtonElement>('[data-mcp-fullscreen]')!;
  const wide = matchMedia('(min-width: 861px)');
  const canPin = matchMedia('(min-width: 861px) and (min-height: 600px), (max-width: 860px) and (min-height: 760px)');
  const events = new AbortController();
  let active: { context: gsap.Context; scene: ReturnType<typeof mountScrollScene> } | undefined;
  let inlineScroll = 0;
  let layoutFrame = 0;
  let opening = false;
  let requestedNative = false;

  function renderScene(time?: number) {
    if (!animated) return;
    const scroller = theater.open ? theater : undefined;
    let scene!: ReturnType<typeof mountScrollScene>;
    const context = gsap.context(() => {
      scene = mountScrollScene(page, demo, stage, { wide: wide.matches, pin: Boolean(scroller) || canPin.matches, scroller });
    }, demo);
    active = { context, scene };
    if (time === undefined) return;
    ScrollTrigger.refresh();
    scene.seek(time);
  }

  function disposeScene() {
    if (!active) return 0;
    const time = active.scene.time();
    active.context.revert();
    active.scene.dispose();
    active = undefined;
    return time;
  }

  function setExpanded(expanded: boolean) {
    fullscreen.setAttribute('aria-expanded', String(expanded));
    const label = expanded ? fullscreen.dataset.exit! : fullscreen.dataset.enter!;
    fullscreen.setAttribute('aria-label', label);
    fullscreen.querySelector('span')!.textContent = label;
  }

  function exitNative() {
    if (requestedNative && document.fullscreenElement === document.documentElement) {
      void document.exitFullscreen().catch(() => {});
    }
    requestedNative = false;
  }

  function openTheater() {
    if (opening) return;
    opening = true;
    inlineScroll = window.scrollY;
    const time = active?.scene.time() ?? 0;
    const show = () => {
      opening = false;
      if (events.signal.aborted) {
        exitNative();
        return;
      }
      disposeScene();
      theater.append(stage);
      theater.showModal();
      setExpanded(true);
      renderScene(time);
      fullscreen.focus({ preventScroll: true });
    };

    if (document.fullscreenEnabled && !document.fullscreenElement) {
      void document.documentElement.requestFullscreen().then(() => {
        requestedNative = true;
        show();
      }, show);
    } else {
      show();
    }
  }

  function closeTheater() {
    if (!theater.open) return;
    const time = disposeScene();
    theater.close();
    inline.append(stage);
    exitNative();
    setExpanded(false);
    renderScene(time);
    if (!animated) window.scrollTo({ top: inlineScroll });
    fullscreen.focus({ preventScroll: true });
  }

  if (typeof theater.showModal === 'function') {
    fullscreen.hidden = false;
    fullscreen.addEventListener('click', () => {
      if (theater.open) closeTheater();
      else openTheater();
    }, { signal: events.signal });
    theater.addEventListener('cancel', (event) => {
      event.preventDefault();
      closeTheater();
    }, { signal: events.signal });
    document.addEventListener('fullscreenchange', () => {
      if (requestedNative && !document.fullscreenElement) closeTheater();
    }, { signal: events.signal });
  }

  if (animated) {
    const updateLayout = () => {
      cancelAnimationFrame(layoutFrame);
      layoutFrame = requestAnimationFrame(() => {
        const time = theater.open ? active?.scene.time() : active?.scene.resizeTime();
        disposeScene();
        renderScene(time);
      });
    };
    wide.addEventListener('change', updateLayout, { signal: events.signal });
    canPin.addEventListener('change', updateLayout, { signal: events.signal });
  }
  renderScene();

  return () => {
    events.abort();
    cancelAnimationFrame(layoutFrame);
    disposeScene();
    if (theater.open) theater.close();
    inline.append(stage);
    exitNative();
    setExpanded(false);
    fullscreen.hidden = true;
  };
}

function mountScrollScene(page: HTMLElement, demo: HTMLElement, stage: HTMLElement, { wide, pin, scroller }: DemoLayout) {
  const hint = stage.querySelector<HTMLElement>('[data-mcp-scroll-hint]')!;
  const steps = stage.querySelector<HTMLElement>('[data-mcp-steps]')!;
  const stepButtons = [...steps.querySelectorAll<HTMLButtonElement>('[data-mcp-step]')];
  const chat = stage.querySelector<HTMLElement>('[data-mcp-chat]')!;
  const intro = chat.querySelector<HTMLElement>('[data-mcp-chat-intro]')!;
  const placeholder = chat.querySelector<HTMLElement>('[data-mcp-placeholder]')!;
  const draft = chat.querySelector<HTMLElement>('[data-mcp-draft]')!;
  const send = chat.querySelector<HTMLElement>('[data-mcp-send]')!;
  const request = chat.querySelector<HTMLElement>('[data-mcp-request]')!;
  const result = chat.querySelector<HTMLElement>('[data-mcp-result]')!;
  const [connect, run] = chat.querySelectorAll('[data-mcp-call]');
  const [connected, completed] = chat.querySelectorAll('[data-mcp-check]');
  const workspace = stage.querySelector<HTMLElement>('[data-mcp-workspace]')!;
  const client = workspace.querySelector<HTMLElement>('[data-mcp-client]')!;
  const home = client.querySelector<HTMLElement>('[data-mcp-client-home]')!;
  const homeTab = client.querySelector<HTMLButtonElement>('.mcp-client-home-tab')!;
  const sshTab = client.querySelector<HTMLButtonElement>('.mcp-client-ssh-tab')!;
  const clientButtons = [...client.querySelectorAll<HTMLButtonElement>('[data-mcp-client-jump]')];
  const snap = stage.querySelector<HTMLElement>('[data-mcp-snap]')!;
  const loading = client.querySelector<HTMLElement>('[data-mcp-loading]')!;
  const meter = loading.querySelector<HTMLElement>('[data-mcp-connect-meter]')!;
  const status = loading.querySelector<HTMLElement>('[data-mcp-connect-status]')!;
  const terminal = client.querySelector<HTMLElement>('[data-mcp-terminal]')!;
  const shell = mountTerminalReplay(terminal);
  const terminalState = { echo: 0, output: 0 };
  const characters = [...request.querySelector('blockquote')!.textContent!.trim()];
  const typed = { count: 0 };
  const events = new AbortController();

  const connectStart = 1.93;
  const homeExit = 3.68;
  const terminalStart = homeExit + 0.82;
  const runStart = terminalStart + 0.4;
  const inputStart = runStart + 0.17;
  const resultStart = inputStart + 1.26;
  const immersive = pin && !scroller;
  const chatFull = wide ? { width: '100%' } : { height: '100%' };
  const chatSplit = wide ? { width: '46.6%' } : { height: '63.6%' };
  const header = page.querySelector<HTMLElement>('.header')!;
  const stageOffset = () => header.offsetHeight + 10;
  let currentStep = -1;
  let visibleCharacters = -1;
  let activeTime: number | undefined;
  let viewportWidth = innerWidth;
  let viewportHeight = innerHeight;

  demo.dataset.mcpScrub = wide ? 'wide' : 'compact';
  hint.hidden = false;
  steps.hidden = false;

  gsap.set(chat, chatFull);
  gsap.set(intro, { autoAlpha: 1 });
  gsap.set([request, connect, run], { autoAlpha: 0, y: 6 });
  gsap.set([connected, completed], { autoAlpha: 0, scale: 0.58 });
  gsap.set(snap, { autoAlpha: 0 });
  gsap.set(workspace, { autoAlpha: 0, xPercent: 105, y: -8, scale: 0.94 });
  gsap.set(home, { autoAlpha: 1 });
  gsap.set(meter, { scaleX: 0.08 });
  gsap.set(terminal, { autoAlpha: 0, y: 8 });
  gsap.set(result, { autoAlpha: 0, y: 6 });

  const timeline = gsap.timeline({ paused: true, defaults: { ease: 'power2.out' } });
  timeline
    .to(placeholder, { autoAlpha: 0, duration: 0.13 }, 0.15)
    .to(typed, { count: characters.length, duration: 1.13, ease: 'none' }, 0.18)
    .to(send, { scale: 0.8, duration: 0.1 }, 1.32)
    .to(send, { scale: 1, duration: 0.17 }, 1.42)
    .to([draft, intro], { autoAlpha: 0, duration: 0.22 }, 1.42)
    .to(request, { autoAlpha: 1, y: 0, duration: 0.32 }, 1.5)
    .to(placeholder, { autoAlpha: 1, duration: 0.22 }, 1.65)
    .to(connect, { autoAlpha: 1, y: 0, duration: 0.26 }, connectStart)
    .to(snap, { autoAlpha: 1, duration: 0.23 }, connectStart)
    .fromTo(chat, chatFull, { ...chatSplit, duration: 0.69, ease: 'power2.inOut', immediateRender: false }, 2.09)
    .to(workspace, { autoAlpha: 1, xPercent: 0, y: 0, scale: 1, duration: 0.81, ease: 'power3.out' }, 2.15)
    .to(snap, { autoAlpha: 0, duration: 0.22 }, 2.85)
    .to(home, { autoAlpha: 0, y: -6, duration: 0.47 }, homeExit)
    .to(loading, { autoAlpha: 1, duration: 0.25 }, homeExit + 0.1)
    .to(meter, { scaleX: 1, duration: terminalStart - homeExit - 0.13, ease: 'none' }, homeExit + 0.11)
    .to(loading, { autoAlpha: 0, duration: 0.24 }, terminalStart - 0.13)
    .to(terminal, { autoAlpha: 1, y: 0, duration: 0.29 }, terminalStart)
    .to(connected, { autoAlpha: 1, scale: 1, duration: 0.24 }, terminalStart + 0.14)
    .to(run, { autoAlpha: 1, y: 0, duration: 0.24 }, runStart)
    .to(terminalState, { echo: shell.cells, duration: 1.22, ease: 'none' }, inputStart)
    .to(terminalState, { output: shell.rows, duration: 0.44, ease: 'none' }, resultStart)
    .to(completed, { autoAlpha: 1, scale: 1, duration: 0.2 }, resultStart + 0.52)
    .to(result, { autoAlpha: 1, y: 0, duration: 0.32 }, resultStart + 0.75)
    .to({}, { duration: 0.42 }, resultStart + 1.07)
    .addLabel('expanded', 1.14)
    .addLabel('request', 1.85)
    .addLabel('docked', 3.1)
    .addLabel('home', homeExit - 0.2)
    .addLabel('connecting', homeExit + 0.48)
    .addLabel('connect', runStart - 0.03)
    .addLabel('run', resultStart - 0.02)
    .addLabel('output', resultStart + 0.49)
    .addLabel('result', resultStart + 1.11);
  const storyDuration = timeline.duration();

  if (immersive) {
    const surface = stage.querySelector<HTMLElement>('[data-mcp-surface]')!;
    const desktop = surface.querySelector<HTMLElement>('.mcp-desktop')!;
    const frameChrome = surface.offsetHeight - desktop.offsetHeight;
    const card = {
      width: () => stage.clientWidth,
      height: () => stage.clientHeight,
      y: 0,
      borderRadius: getComputedStyle(surface).borderTopLeftRadius,
    };
    gsap.set(stage, { '--mcp-frame-chrome': `${frameChrome}px` });
    gsap.set(surface, { xPercent: -50 });
    demo.dataset.mcpImmersive = '';
    timeline.fromTo(surface, card, {
      width: () => document.documentElement.clientWidth,
      height: () => innerHeight,
      y: () => -stageOffset(),
      borderRadius: 0,
      duration: 1.08,
      ease: 'power2.inOut',
    }, 0.03).to(surface, { ...card, duration: 0.89, ease: 'power2.inOut' }, storyDuration + 0.06);
  }

  if (!wide) {
    const composer = chat.querySelector('[data-mcp-composer]')!;
    timeline.to(composer, { autoAlpha: 0, duration: 0.2 }, 2.1)
      .set(composer, { display: 'none' }, 2.3);
  }

  function syncScene() {
    const count = Math.round(typed.count);
    if (count !== visibleCharacters) {
      visibleCharacters = count;
      draft.textContent = characters.slice(0, count).join('');
    }

    const time = timeline.time();
    shell.render(Math.floor(terminalState.echo + 0.0001), Math.floor(terminalState.output + 0.0001), time >= resultStart);
    const session = time < homeExit + 0.1 ? 'home' : time < terminalStart ? 'connecting' : 'connected';
    if (client.dataset.session !== session) {
      client.dataset.session = session;
      sshTab.hidden = session === 'home';
      const [selected, inactive] = session === 'home' ? [homeTab, sshTab] : [sshTab, homeTab];
      selected.setAttribute('aria-current', 'true');
      inactive.removeAttribute('aria-current');
    }
    if (session === 'connecting') {
      const phase = time < homeExit + 0.36 ? 'connecting' : time < terminalStart - 0.2 ? 'authenticating' : 'opening';
      const label = status.dataset[phase] ?? '';
      if (status.textContent !== label) status.textContent = label;
    }
    if ((innerWidth >= 861) === wide) activeTime = time > 0 && time < timeline.duration() ? time : undefined;
    const next = time < connectStart ? 0 : time < runStart ? 1 : time < resultStart ? 2 : 3;
    if (currentStep === next) return;
    stepButtons[currentStep]?.removeAttribute('aria-current');
    stepButtons[next].setAttribute('aria-current', 'step');
    demo.dataset.step = stepButtons[next].dataset.mcpStep;
    currentStep = next;
  }

  const stageStart = () => `top ${stageOffset()}px`;
  const trackEnd = () => {
    const height = scroller?.clientHeight ?? innerHeight;
    const pixelsPerSecond = Math.max(wide ? 228 : 176, height * (wide ? 0.29 : 0.244));
    return `+=${Math.round(pixelsPerSecond * timeline.duration() * 1.4)}`;
  };
  const trigger = ScrollTrigger.create({
    animation: timeline,
    trigger: stage,
    scroller,
    start: scroller ? 'top top' : pin ? stageStart : 'top 90%',
    end: pin ? trackEnd : stageStart,
    pin,
    scrub: true,
    snap: pin ? magneticSnap(timeline, ['expanded', 'request', 'docked', 'home', 'connecting', 'connect', 'run', 'output', 'result']) : undefined,
    anticipatePin: pin ? 1 : 0,
    invalidateOnRefresh: immersive,
    onUpdate: syncScene,
    onRefresh() {
      viewportWidth = innerWidth;
      viewportHeight = innerHeight;
      syncScene();
    },
  });
  syncScene();

  function seek(time: number, behavior: ScrollBehavior = 'instant') {
    const progress = Math.min(time / timeline.duration(), 1);
    const top = trigger.start + (trigger.end - trigger.start) * progress;
    (scroller ?? window).scrollTo({ top, behavior });
    if (behavior === 'instant') ScrollTrigger.update();
  }

  function jump(label: string) {
    if (viewportWidth !== innerWidth || viewportHeight !== innerHeight) ScrollTrigger.refresh();
    seek(timeline.labels[label], 'smooth');
  }

  for (const step of stepButtons) step.addEventListener('click', () => jump(step.dataset.mcpStep!), { signal: events.signal });
  for (const button of clientButtons) {
    button.disabled = false;
    button.addEventListener('click', () => {
      if (button === sshTab || home.contains(button)) stepButtons[1].focus({ preventScroll: true });
      jump(button.dataset.mcpClientJump!);
    }, { signal: events.signal });
  }

  demo.querySelector('.mcp-inspector')?.addEventListener('toggle', () => ScrollTrigger.refresh(), { signal: events.signal });

  function dispose() {
    events.abort();
    hint.hidden = true;
    steps.hidden = true;
    draft.textContent = '';
    shell.reset();
    client.dataset.session = 'connected';
    sshTab.hidden = false;
    homeTab.removeAttribute('aria-current');
    sshTab.setAttribute('aria-current', 'true');
    clientButtons.forEach((button) => { button.disabled = true; });
    stepButtons[currentStep]?.removeAttribute('aria-current');
    delete demo.dataset.step;
    delete demo.dataset.mcpScrub;
    delete demo.dataset.mcpImmersive;
  }

  return { time: () => timeline.time(), resizeTime: () => activeTime, seek, dispose };
}
