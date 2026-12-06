import { gsap } from 'gsap';
import type { ScrollTrigger } from 'gsap/ScrollTrigger';

export function magneticSnap(timeline: gsap.core.Timeline, labels: readonly string[]): ScrollTrigger.SnapVars {
  return {
    delay: 0.18,
    duration: { min: 0.18, max: 0.36 },
    ease: 'power2.out',
    inertia: false,
    directional: false,
    snapTo(progress, trigger) {
      if (!trigger) return progress;
      const points = [0, ...labels.map((label) => timeline.labels[label] / timeline.duration()), 1];
      const closest = gsap.utils.snap(points, progress);
      const distance = Math.abs(closest - progress) * (trigger.end - trigger.start);
      const viewport = trigger.scroller instanceof HTMLElement ? trigger.scroller.clientHeight : innerHeight;
      return distance <= Math.min(112, viewport * 0.14) ? closest : progress;
    },
  };
}
