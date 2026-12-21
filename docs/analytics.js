// Website statistics with PostHog: page views and clicks, to learn how the site is used.
// No cookies and nothing kept in the browser (persistence: memory), no session recording,
// no profile of the visitor, and nothing is sent when the browser asks not to be tracked.
(function () {
  if (location.hostname !== 'voila-app.dev') return;          // not on previews or local copies
  var script = document.createElement('script');
  script.async = true;
  script.crossOrigin = 'anonymous';
  script.src = 'https://us-assets.i.posthog.com/static/array.js';
  script.onload = function () {
    if (!window.posthog || !window.posthog.init) return;
    window.posthog.init('phc_oCdM8pzkCh5RuRcE5fjYUJxkJuAznfwacq3LQfWcvHfh', {
      api_host: 'https://us.i.posthog.com',
      persistence: 'memory',
      person_profiles: 'identified_only',
      respect_dnt: true,
      disable_session_recording: true,
      disable_surveys: true,
      capture_pageview: true,
      capture_pageleave: true,
      autocapture: true
    });
  };
  document.head.appendChild(script);
})();
