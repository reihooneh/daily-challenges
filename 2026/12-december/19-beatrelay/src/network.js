// The street network: adjacency in compressed sparse rows, Dijkstra with a
// binary heap (Dijkstra 1959), and a bounded cache of shortest-path trees.

export class Network {
  constructor(scenario) {
    const { n, edges, xs, ys, zoneOf } = scenario;
    this.n = n; this.xs = xs; this.ys = ys; this.zoneOf = zoneOf;
    const deg = new Int32Array(n + 1);
    for (const [a, b] of edges) { deg[a + 1]++; deg[b + 1]++; }
    for (let i = 0; i < n; i++) deg[i + 1] += deg[i];
    this.start = deg;
    this.to = new Int32Array(deg[n]);
    this.w = new Float64Array(deg[n]);
    const fill = deg.slice(0, n);
    for (const [a, b, len] of edges) {
      this.to[fill[a]] = b; this.w[fill[a]++] = len;
      this.to[fill[b]] = a; this.w[fill[b]++] = len;
    }
    this.cache = new Map();
    // Cap the cache at about 160 MB of distances whatever the town size.
    this.cacheLimit = Math.max(16, Math.floor(2e7 / n));
    this.nodesByZone = [];
    for (let z = 0; z < scenario.zones.length; z++) this.nodesByZone.push([]);
    for (let i = 0; i < n; i++) this.nodesByZone[zoneOf[i]].push(i);
  }

  straight(a, b) { return Math.hypot(this.xs[a] - this.xs[b], this.ys[a] - this.ys[b]); }

  // Single-source shortest paths; unreachable nodes stay at Infinity.
  dijkstra(src) {
    const n = this.n, dist = new Float64Array(n).fill(Infinity);
    const heapN = new Int32Array(this.to.length + 1), heapD = new Float64Array(this.to.length + 1);
    let size = 0;
    const push = (node, d) => {
      let i = size++;
      while (i > 0) {
        const p = (i - 1) >> 1;
        if (heapD[p] <= d) break;
        heapN[i] = heapN[p]; heapD[i] = heapD[p]; i = p;
      }
      heapN[i] = node; heapD[i] = d;
    };
    const pop = () => {
      const node = heapN[0], d = heapD[0];
      const lastN = heapN[--size], lastD = heapD[size];
      let i = 0;
      for (;;) {
        let c = 2 * i + 1;
        if (c >= size) break;
        if (c + 1 < size && heapD[c + 1] < heapD[c]) c++;
        if (heapD[c] >= lastD) break;
        heapN[i] = heapN[c]; heapD[i] = heapD[c]; i = c;
      }
      heapN[i] = lastN; heapD[i] = lastD;
      return [node, d];
    };
    dist[src] = 0; push(src, 0);
    while (size > 0) {
      const [u, d] = pop();
      if (d > dist[u]) continue;
      for (let k = this.start[u]; k < this.start[u + 1]; k++) {
        const v = this.to[k], nd = d + this.w[k];
        if (nd < dist[v]) { dist[v] = nd; push(v, nd); }
      }
    }
    return dist;
  }

  distFrom(src) {
    let d = this.cache.get(src);
    if (!d) {
      if (this.cache.size >= this.cacheLimit) this.cache.delete(this.cache.keys().next().value);
      d = this.dijkstra(src);
      this.cache.set(src, d);
    }
    return d;
  }

  // Number of connected components (union-find), for the input check.
  components() {
    const parent = new Int32Array(this.n).map((_, i) => i);
    const find = (x) => { while (parent[x] !== x) { parent[x] = parent[parent[x]]; x = parent[x]; } return x; };
    for (let u = 0; u < this.n; u++) {
      for (let k = this.start[u]; k < this.start[u + 1]; k++) {
        const a = find(u), b = find(this.to[k]);
        if (a !== b) parent[a] = b;
      }
    }
    let c = 0;
    for (let i = 0; i < this.n; i++) if (find(i) === i) c++;
    return c;
  }
}

// Floyd-Warshall, O(n^3): only for checking Dijkstra on small graphs.
export function floydWarshall(net) {
  const n = net.n, D = Array.from({ length: n }, () => new Float64Array(n).fill(Infinity));
  for (let i = 0; i < n; i++) D[i][i] = 0;
  for (let u = 0; u < n; u++) {
    for (let k = net.start[u]; k < net.start[u + 1]; k++) D[u][net.to[k]] = Math.min(D[u][net.to[k]], net.w[k]);
  }
  for (let k = 0; k < n; k++) for (let i = 0; i < n; i++) {
    const dik = D[i][k];
    if (dik === Infinity) continue;
    for (let j = 0; j < n; j++) if (dik + D[k][j] < D[i][j]) D[i][j] = dik + D[k][j];
  }
  return D;
}
