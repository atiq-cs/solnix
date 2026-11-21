// lib.js: the gate page's external script.  Pure computations with known answers, and a canvas drawing.

// The primes below n (sieve of Eratosthenes).
function sieve(n) {
  const composite = new Uint8Array(n);
  const primes = [];
  for (let i = 2; i < n; i++) {
    if (composite[i]) continue;
    primes.push(i);
    for (let j = i * i; j < n; j += i) composite[j] = 1;
  }
  return primes;
}

// The nth Fibonacci number, recursively: exercises V8's calls and JIT tiers.
function fib(n) {
  return n < 2 ? n : fib(n - 1) + fib(n - 2);
}

// A 32-bit FNV-1a hash of a string, in hex.
function checksum(s) {
  let h = 0x811c9dc5;
  for (let i = 0; i < s.length; i++) {
    h ^= s.charCodeAt(i);
    h = Math.imul(h, 0x01000193) >>> 0;
  }
  return h.toString(16);
}

// Red and green vertical stripes, 20 px wide, across the canvas.
function drawStripes(canvas) {
  const ctx = canvas.getContext("2d");
  for (let x = 0; x < canvas.width; x += 20) {
    ctx.fillStyle = (x / 20) % 2 ? "rgb(0, 200, 0)" : "rgb(220, 0, 0)";
    ctx.fillRect(x, 0, 20, canvas.height);
  }
}
