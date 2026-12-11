// The chosen sidekick: the LED matrix dither blob, without the drips, with the agent layer on top.
Srin.register(Srin.ditherKit({
  id: 'sidekick', label: 'Sidekick', matrix: true, pixel: 1.3, glow: 0.55, speed: 80,
  pal: [[8, 20, 8], [40, 85, 43], [85, 167, 92], [164, 239, 167], [234, 255, 234]],
  plugin: (kit) => Srin.agentPlugin?.(kit) ?? null,
}));
