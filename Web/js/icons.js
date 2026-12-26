const line = body => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${body}</svg>`;

export const icons = {
  windows: line('<rect x="3" y="4.5" width="8" height="6.2" rx="1.6"/><rect x="13" y="4.5" width="8" height="8.6" rx="1.6"/><rect x="3" y="13.2" width="8" height="6.3" rx="1.6"/><rect x="13" y="15.6" width="8" height="3.9" rx="1.6"/>'),
  search: line('<circle cx="10.6" cy="10.6" r="6.1"/><path d="m15.2 15.2 4.9 4.9"/>'),
  apps: line('<rect x="2.8" y="7.6" width="11.4" height="11.4" rx="3"/><path d="M8.4 4.8h9.2a3.6 3.6 0 0 1 3.6 3.6v7.2"/>'),
  left: line('<path d="M14.5 5.5 8 12l6.5 6.5"/>'),
  right: line('<path d="M9.5 5.5 16 12l-6.5 6.5"/>'),
  globe: line('<circle cx="12" cy="12" r="8.6"/><path d="M3.4 12h17.2M12 3.4c2.6 2.5 3.8 5.4 3.8 8.6s-1.200 6.100-3.800 8.600c-2.600-2.500-3.800-5.400-3.800-8.600s1.200-6.100 3.800-8.600Z"/>'),
  lock: line('<rect x="5" y="10.6" width="14" height="9.6" rx="2.6"/><path d="M8.2 10.600V7.800a3.800 3.800 0 0 1 7.600 0v2.800"/>'),
  sound: line('<path d="M4 9.700v4.600h3.200l4.600 3.900V5.800L7.200 9.700H4Z"/><path d="M15.400 9.200a4 4 0 0 1 0 5.600M18 6.800a7.400 7.400 0 0 1 0 10.400"/>'),
  mute: line('<path d="M4 9.700v4.600h3.200l4.600 3.900V5.800L7.200 9.700H4Z"/><path d="m15.600 9.700 4.800 4.800M20.400 9.700l-4.800 4.800"/>'),
  paste: line('<rect x="5" y="5" width="14" height="15.600" rx="2.800"/><path d="M9 5.400V4.800c0-1 .8-1.600 1.700-1.600h2.600c.9 0 1.700.6 1.700 1.600v.6c0 .7-.5 1.200-1.200 1.200h-3.600c-.7 0-1.200-.5-1.200-1.200ZM9 12h6M9 15.600h4"/>'),
  controls: line('<path d="M4 8h9M18.500 8H20M4 16h1.500M11 16h9"/><circle cx="15.800" cy="8" r="2.500"/><circle cx="8.200" cy="16" r="2.500"/>'),
  laptop: `<svg viewBox="0 0 96 96" fill="none" stroke="currentColor" stroke-width="3.400" stroke-linejoin="round" aria-hidden="true"><path d="M20 62V31a7 7 0 0 1 7-7h42a7 7 0 0 1 7 7v31"/><path d="M11 62h27.500c1.200 0 1.700 3.400 3.400 3.400h12.200c1.700 0 2.200-3.400 3.400-3.400H85v3.600a6.400 6.400 0 0 1-6.400 6.400H17.400a6.400 6.400 0 0 1-6.400-6.400V62Z"/></svg>`,
};
