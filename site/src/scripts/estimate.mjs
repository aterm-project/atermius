// Packs may be stacked. Overprovision when a larger pack costs less.
export function quote(plans, need, nodes) {
  if (!Number.isInteger(nodes) || nodes < 0 || nodes > 1000 || !plans[need]) return null;
  const packs = [{ price: 0, counts: [0, 0, 0] }];
  const sizes = [1, 5, 10];
  for (let n = 1; n <= nodes; n++) {
    const choices = sizes.map((size, index) => {
      const previous = packs[Math.max(0, n - size)];
      const counts = [...previous.counts];
      counts[index]++;
      return { price: previous.price + [1, 4, 7][index], counts };
    });
    packs.push(choices.sort((a, b) => a.price - b.price || b.counts[2] - a.counts[2] || b.counts[1] - a.counts[1])[0]);
  }
  return plans
    .slice(Math.max(need, nodes ? 1 : 0))
    .map((plan) => {
      const pack = packs[Math.max(0, nodes - plan.nodes)];
      return { plan, pack, total: plan.price + pack.price };
    })
    .sort((a, b) => a.total - b.total || b.plan.nodes - a.plan.nodes)[0];
}
