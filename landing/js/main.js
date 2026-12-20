// The Quick Add line on the home page types a few examples and colours the
// parts ToDoz recognises. With "reduce motion" on, the first example stays put.

document.addEventListener('DOMContentLoaded', () => {
  const box = document.getElementById('quickadd-text');
  if (!box) return;
  if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;

  const examples = [
    'Call the dentist tomorrow at 10am p1 #home',
    'Team meeting every 1st wed at 10am #work',
    'Water the plants every other day %garden',
    'Pay rent every month #home'
  ];

  // dates and times, priority, #project, %label
  const token = /(tomorrow|today|every!? (?:other |\d+(?:st|nd|rd|th) )?\w+|at \d{1,2}(?::\d\d)?\s?(?:am|pm))|(\bp[1-4]\b)|(#\w+)|(%\w+)/gi;

  function render(text) {
    box.textContent = '';
    let last = 0;
    for (const m of text.matchAll(token)) {
      if (m.index > last) box.append(text.slice(last, m.index));
      const span = document.createElement('span');
      span.className = m[1] ? 't-date' : m[2] ? 't-pri' : m[3] ? 't-proj' : 't-label';
      span.textContent = m[0];
      box.append(span);
      last = m.index + m[0].length;
    }
    if (last < text.length) box.append(text.slice(last));
  }

  let exampleIndex = 0;
  let charIndex = 0;
  let deleting = false;

  function step() {
    const current = examples[exampleIndex];
    charIndex += deleting ? -1 : 1;
    render(current.substring(0, charIndex));

    let delay = deleting ? 25 : 55;
    if (!deleting && charIndex === current.length) {
      delay = 3000;
      deleting = true;
    } else if (deleting && charIndex === 0) {
      deleting = false;
      exampleIndex = (exampleIndex + 1) % examples.length;
      delay = 500;
    }
    setTimeout(step, delay);
  }

  setTimeout(step, 3500);
});
