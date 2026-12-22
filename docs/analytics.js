// Website statistics with PostHog: page views and clicks, to learn how the site is used.
// These few lines send them directly: no script from another site is loaded into the pages
// (the Download button is on them), no cookies, nothing kept in the browser, no profile of
// the visitor, and nothing is sent when the browser asks not to be tracked.
(function () {
  if (location.hostname !== 'voila-app.dev') return;          // not on previews or local copies
  if (navigator.doNotTrack === '1' || window.doNotTrack === '1') return;

  var KEY = 'phc_oCdM8pzkCh5RuRcE5fjYUJxkJuAznfwacq3LQfWcvHfh';
  var ENDPOINT = 'https://us.i.posthog.com/i/v0/e/';
  // Made anew on every page load and kept nowhere: visits are not linked to one another.
  var id = (window.crypto && crypto.randomUUID) ? crypto.randomUUID()
    : String(Date.now()) + '-' + String(Math.random()).slice(2);

  function referringDomain() {
    try { return document.referrer ? new URL(document.referrer).hostname : '$direct'; } catch (e) { return '$direct'; }
  }

  function send(event, extra) {
    var properties = {
      $current_url: location.origin + location.pathname,
      $host: location.hostname,
      $pathname: location.pathname,
      $referrer: document.referrer || '$direct',
      $referring_domain: referringDomain(),
      $screen_width: screen.width,
      $screen_height: screen.height,
      $viewport_width: window.innerWidth,
      $viewport_height: window.innerHeight,
      $raw_user_agent: navigator.userAgent,
      $lib: 'voila-web',
      $process_person_profile: false
    };
    for (var name in extra) properties[name] = extra[name];
    var body = JSON.stringify({ api_key: KEY, event: event, distinct_id: id, properties: properties,
                                timestamp: new Date().toISOString() });
    try {
      if (!navigator.sendBeacon || !navigator.sendBeacon(ENDPOINT, body)) {
        fetch(ENDPOINT, { method: 'POST', body: body, keepalive: true, credentials: 'omit' });
      }
    } catch (e) { /* statistics never get in the way of the page */ }
  }

  send('$pageview');

  // Clicks on links and buttons: where the link goes and its words (the site's own text).
  document.addEventListener('click', function (event) {
    var target = event.target && event.target.closest ? event.target.closest('a, button') : null;
    if (!target) return;
    var href = target.getAttribute('href') || '';
    send(/\.dmg$/.test(href) ? 'download_clicked' : 'click', {
      href: href,
      text: (target.textContent || '').replace(/\s+/g, ' ').trim().slice(0, 60),
      tag: target.tagName.toLowerCase()
    });
  }, true);
})();
