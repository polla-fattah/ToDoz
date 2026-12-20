// The Quick Add line on the home page types a few examples, slowly.
// With "reduce motion" switched on it just shows the first one.

document.addEventListener('DOMContentLoaded', () => {
  const quickAddText = document.getElementById('quickadd-text');
  if (!quickAddText) return;
  if (window.matchMedia('(prefers-reduced-motion: reduce)').matches) return;

  const examples = [
    'Call the dentist tomorrow at 10am p1 #home',
    'Pay rent every month on the 1st #home',
    'Team meeting every 1st wed at 10am #work',
    'Water the plants every other day %garden'
  ];
  let exampleIndex = 0;
  let charIndex = 0;
  let isDeleting = false;

  function typeEffect() {
    const current = examples[exampleIndex];
    charIndex += isDeleting ? -1 : 1;
    quickAddText.textContent = current.substring(0, charIndex);

    let speed = isDeleting ? 30 : 60;

    if (!isDeleting && charIndex === current.length) {
      speed = 3000;
      isDeleting = true;
    } else if (isDeleting && charIndex === 0) {
      isDeleting = false;
      exampleIndex = (exampleIndex + 1) % examples.length;
      speed = 500;
    }

    setTimeout(typeEffect, speed);
  }

  setTimeout(typeEffect, 3000);
});
