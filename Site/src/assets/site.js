// The whole of the site's script: the two email forms, and opening a question
// that was linked to. No storage, no cookies, no requests unless a form with a
// configured endpoint is submitted.

(function () {
  'use strict';

  var EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/;

  var messages = {
    invalid: 'That doesn\u2019t look like an email address. Check it and try again.',
    preview: 'Preview only: nothing was sent.',
    sending: 'Sending.',
    limited: 'Too many tries from here. Give it a few minutes.',
    failed: 'That didn\u2019t go through. Try again in a minute.',
    '/subscribe': 'Check your inbox. There\u2019s one link to confirm, and then you\u2019re on the list.',
    '/delete-by-email': 'If that address was on the list, it\u2019s deleted now.',
  };

  function setUp(form) {
    // Empty endpoint means preview mode: validate, say so, send and keep nothing.
    var endpoint = form.getAttribute('data-endpoint');
    var path = form.getAttribute('data-path');
    var input = form.querySelector('input[type="email"]');
    var trap = form.querySelector('input[name="company"]');
    var button = form.querySelector('button');
    var status = form.querySelector('.form-status');

    form.noValidate = true;
    button.disabled = false;

    function say(state, text) {
      status.setAttribute('data-state', state);
      status.textContent = text;
      if (state === 'error') {
        input.setAttribute('aria-invalid', 'true');
      } else {
        input.removeAttribute('aria-invalid');
      }
    }

    input.addEventListener('input', function () {
      if (input.getAttribute('aria-invalid')) say('', '');
    });

    form.addEventListener('submit', function (event) {
      event.preventDefault();
      var email = input.value.trim();

      if (email.length > 254 || !EMAIL.test(email)) {
        say('error', messages.invalid);
        input.focus();
        return;
      }

      if (!endpoint) {
        say('preview', messages.preview);
        return;
      }

      button.disabled = true;
      say('', messages.sending);

      fetch(endpoint + path, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
        body: JSON.stringify({ email: email, company: trap ? trap.value : '' }),
        credentials: 'omit',
        referrerPolicy: 'no-referrer',
      })
        .then(function (response) {
          if (response.ok) {
            form.reset();
            say('done', messages[path]);
          } else if (response.status === 429) {
            say('error', messages.limited);
          } else {
            say('error', messages.failed);
          }
        })
        .catch(function () {
          say('error', messages.failed);
        })
        .then(function () {
          button.disabled = false;
        });
    });
  }

  Array.prototype.forEach.call(document.querySelectorAll('form[data-endpoint]'), setUp);

  // A link to #vpn or #certificate should land on an open answer.
  function openTarget() {
    var id = location.hash.slice(1);
    var target = id && document.getElementById(id);
    if (target && target.tagName === 'DETAILS') target.open = true;
  }

  window.addEventListener('hashchange', openTarget);
  openTarget();
})();
