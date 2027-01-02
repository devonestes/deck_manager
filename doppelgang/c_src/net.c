// The arithmetic of the learned networks (Doppelgang.Native). Stateless: every call gets the weights as binaries of
// 32-bit floats and checks each one's size against the shape before anything is read. A network is one hidden layer:
//   out[o] = b2[o] + sum_h act(b1[h] + sum_k w1[h][k] * z[k]) * w2[h][o] + sum_k u[k] * z[k],  z = clip((x - mean) / sd)
// Matrix products come from Accelerate (macOS), from OpenBLAS (-DOPENBLAS) or, without either, from plain loops.
#ifdef __APPLE__
#define ACCELERATE_NEW_LAPACK
#include <Accelerate/Accelerate.h>
#define BLAS
#elif defined(OPENBLAS)
#include <cblas.h>
extern void openblas_set_num_threads(int);
#define BLAS
#endif
#include <erl_nif.h>
#include <math.h>
#include <stdint.h>
#include <string.h>

#define MAX_SIDE 65536
#define MAX_OUT 4096
#define TERM static ERL_NIF_TERM

typedef struct { float *p; size_t n; } Buf;

static float *take(size_t n) { return enif_alloc((n ? n : 1) * sizeof(float)); }

static void single_thread(void) {
#ifdef __APPLE__
  // One network a scheduler: the machine is shared among them already.
  static __thread int done = 0;
  if (!done) {
    if (__builtin_available(macOS 15.0, *)) BLASSetThreading(BLAS_THREADING_SINGLE_THREADED);
    done = 1;
  }
#elif defined(OPENBLAS)
  // (For the whole process there, once.)
  static volatile int done = 0;
  if (!done) { done = 1; openblas_set_num_threads(1); }
#endif
}

// c (n x m) = a (n x k) * b' (b is m x k)
static void mul_abt(int n, int m, int k, const float *a, const float *b, float *c) {
#ifdef BLAS
  if (n == 1)
    cblas_sgemv(CblasRowMajor, CblasNoTrans, m, k, 1, b, k, a, 1, 0, c, 1);
  else
    cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, n, m, k, 1, a, k, b, k, 0, c, m);
#else
  for (int i = 0; i < n; i++)
    for (int j = 0; j < m; j++) {
      const float *x = a + (size_t)i * k, *y = b + (size_t)j * k;
      float s = 0;
      for (int l = 0; l < k; l++) s += x[l] * y[l];
      c[(size_t)i * m + j] = s;
    }
#endif
}

// c (m x k) = g' (g is n x m) * a (n x k)
static void mul_gta(int n, int m, int k, const float *g, const float *a, float *c) {
#ifdef BLAS
  cblas_sgemm(CblasRowMajor, CblasTrans, CblasNoTrans, m, k, n, 1, g, m, a, k, 0, c, k);
#else
  memset(c, 0, sizeof(float) * (size_t)m * k);
  for (int i = 0; i < n; i++)
    for (int j = 0; j < m; j++) {
      float s = g[(size_t)i * m + j];
      if (s != 0)
        for (int l = 0; l < k; l++) c[(size_t)j * k + l] += s * a[(size_t)i * k + l];
    }
#endif
}

// A binary of exactly n floats; optional ones may be empty.
static int floats(ErlNifEnv *env, ERL_NIF_TERM t, size_t n, int optional, Buf *out) {
  ErlNifBinary b;
  if (!enif_inspect_binary(env, t, &b)) return 0;
  if (optional && b.size == 0) { out->p = NULL; out->n = 0; return 1; }
  if (b.size != n * sizeof(float)) return 0;
  out->p = (float *)b.data;
  out->n = n;
  return 1;
}

static inline float held(double v) {
  return v > 1e30 ? 1e30f : v < -1e30 ? -1e30f : (float)v;
}

static inline void scale(const float *mean, const float *sd, float clip, int k, float *z) {
  if (mean) for (int i = 0; i < k; i++) z[i] = (z[i] - mean[i]) / sd[i];
  if (clip > 0) for (int i = 0; i < k; i++) z[i] = z[i] > clip ? clip : z[i] < -clip ? -clip : z[i];
}

static void activate(int tanh_, const float *b1, int n, int h, float *a) {
  for (int i = 0; i < n; i++, a += h) {
    if (b1) for (int j = 0; j < h; j++) a[j] += b1[j];
    if (tanh_) for (int j = 0; j < h; j++) a[j] = tanhf(a[j]);
    else for (int j = 0; j < h; j++) a[j] = a[j] > 0 ? a[j] : 0;
  }
}

static ERL_NIF_TERM binary(ErlNifEnv *env, const float *p, size_t n) {
  ERL_NIF_TERM t;
  unsigned char *to = enif_make_new_binary(env, n * sizeof(float), &t);
  memcpy(to, p, n * sizeof(float));
  return t;
}

// run(x, count, {k, h, o}, act, clip, {mean, sd, w1, b1, w2, b2, u}): x a list of k numbers (more are left alone) or a
// binary of count * k floats; a list of count * o numbers. What isn't finite counts as 0: it says nothing.
TERM run(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) {
  int count, k, h, o, act, arity;
  double clip;
  const ERL_NIF_TERM *shape, *net;
  Buf mean, sd, w1, b1, w2, b2, u, x;
  if (!enif_get_int(env, argv[1], &count) || !enif_get_tuple(env, argv[2], &arity, &shape) || arity != 3 ||
      !enif_get_int(env, shape[0], &k) || !enif_get_int(env, shape[1], &h) || !enif_get_int(env, shape[2], &o) ||
      !enif_get_int(env, argv[3], &act) || !enif_get_double(env, argv[4], &clip) ||
      !enif_get_tuple(env, argv[5], &arity, &net) || arity != 7 || count < 1 || count > (1 << 24) || k < 1 ||
      k > MAX_SIDE || h < 1 || h > MAX_SIDE || o < 1 || o > MAX_OUT)
    return enif_make_badarg(env);
  if (!floats(env, net[0], k, 1, &mean) || !floats(env, net[1], k, 1, &sd) || (!mean.p) != (!sd.p) ||
      !floats(env, net[2], (size_t)h * k, 0, &w1) || !floats(env, net[3], h, 1, &b1) ||
      !floats(env, net[4], (size_t)h * o, 0, &w2) || !floats(env, net[5], o, 1, &b2) ||
      !floats(env, net[6], (size_t)k * o, 1, &u))
    return enif_make_badarg(env);

  int list = enif_is_list(env, argv[0]);
  if (list ? count != 1 : !floats(env, argv[0], (size_t)count * k, 0, &x)) return enif_make_badarg(env);

  // Units nothing listens to (a widened network's last ones) needn't be worked out.
  int used = h;
  while (used > 1) {
    int j = 0;
    while (j < o && w2.p[(size_t)(used - 1) * o + j] == 0) j++;
    if (j < o) break;
    used--;
  }

  single_thread();
  int block = count < 256 ? count : 256;
  float *z = take((size_t)block * k), *a = take((size_t)block * used);
  ERL_NIF_TERM *said = enif_alloc(sizeof(ERL_NIF_TERM) * (size_t)count * o), result;

  if (list) {
    ERL_NIF_TERM l = argv[0], head;
    int i = 0;
    double v;
    ErlNifSInt64 whole;
    while (enif_get_list_cell(env, l, &head, &l)) {
      if (i == k) break;
      if (enif_get_double(env, head, &v)) z[i++] = held(v);
      else if (enif_get_int64(env, head, &whole)) z[i++] = held((double)whole);
      else goto bad;
    }
    if (i != k) goto bad;
  }

  for (int at = 0; at < count; at += block) {
    int n = count - at < block ? count - at : block;
    if (!list) memcpy(z, x.p + (size_t)at * k, sizeof(float) * (size_t)n * k);
    for (int i = 0; i < n; i++) scale(mean.p, sd.p, (float)clip, k, z + (size_t)i * k);
    mul_abt(n, used, k, z, w1.p, a);
    activate(act, b1.p, n, used, a);
    for (int i = 0; i < n; i++)
      for (int j = 0; j < o; j++) {
        double s = b2.p ? b2.p[j] : 0;
        const float *r = a + (size_t)i * used, *zi = z + (size_t)i * k;
        for (int m = 0; m < used; m++) s += (double)r[m] * w2.p[(size_t)m * o + j];
        if (u.p) for (int m = 0; m < k; m++) s += (double)zi[m] * u.p[(size_t)m * o + j];
        said[(size_t)(at + i) * o + j] = enif_make_double(env, isfinite(s) ? s : 0.0);
      }
  }
  result = enif_make_list_from_array(env, said, (unsigned)count * o);
  goto done;
bad:
  result = enif_make_badarg(env);
done:
  enif_free(z); enif_free(a); enif_free(said);
  return result;
}

// The rows of many binaries, of 32-bit or 16-bit floats.
typedef struct { const unsigned char **at; size_t n; int half; int k; } Rows;

static int rows(ErlNifEnv *env, ERL_NIF_TERM list, int k, int half, Rows *r) {
  unsigned len;
  ERL_NIF_TERM l = list, head;
  ErlNifBinary b;
  size_t width = (size_t)k * (half ? 2 : 4), n = 0;
  r->at = NULL;
  if (!enif_get_list_length(env, list, &len)) return 0;
  while (enif_get_list_cell(env, l, &head, &l)) {
    if (!enif_inspect_binary(env, head, &b) || b.size % width) return 0;
    n += b.size / width;
  }
  if (n > UINT32_MAX) return 0;
  r->at = enif_alloc(sizeof(void *) * (n ? n : 1));
  r->n = n; r->half = half; r->k = k;
  n = 0;
  for (l = list; enif_get_list_cell(env, l, &head, &l);) {
    enif_inspect_binary(env, head, &b);
    for (size_t i = 0; i < b.size / width; i++) r->at[n++] = b.data + i * width;
  }
  return 1;
}

static inline void row(const Rows *r, size_t i, float *z) {
  if (r->half) {
#if defined(__aarch64__) || defined(__arm__)
    const __fp16 *x = (const __fp16 *)r->at[i];
#else
    const _Float16 *x = (const _Float16 *)r->at[i];
#endif
    for (int j = 0; j < r->k; j++) z[j] = x[j];
  } else memcpy(z, r->at[i], sizeof(float) * r->k);
}

// moments(rows, half, k): {mean, spread} of every input, as binaries.
TERM moments(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) {
  int half, k;
  Rows r;
  if (!enif_get_int(env, argv[1], &half) || !enif_get_int(env, argv[2], &k) || k < 1 || k > MAX_SIDE)
    return enif_make_badarg(env);
  if (!rows(env, argv[0], k, half, &r) || r.n == 0) { if (r.at) enif_free(r.at); return enif_make_badarg(env); }
  double *s = enif_alloc(sizeof(double) * 2 * k);
  float *z = take(k), *m = take(k), *d = take(k);
  memset(s, 0, sizeof(double) * 2 * k);
  for (size_t i = 0; i < r.n; i++) { row(&r, i, z); for (int j = 0; j < k; j++) s[j] += z[j]; }
  for (int j = 0; j < k; j++) s[j] /= r.n;
  for (size_t i = 0; i < r.n; i++) {
    row(&r, i, z);
    for (int j = 0; j < k; j++) { double e = z[j] - s[j]; s[k + j] += e * e; }
  }
  for (int j = 0; j < k; j++) {
    double v = sqrt(s[k + j] / r.n);
    m[j] = isfinite(s[j]) ? s[j] : 0; d[j] = isfinite(v) ? v : 1;
  }
  ERL_NIF_TERM t = enif_make_tuple2(env, binary(env, m, k), binary(env, d, k));
  enif_free(s); enif_free(z); enif_free(m); enif_free(d); enif_free(r.at);
  return t;
}

typedef struct { int k, h; float *w1, *b1, *w2, *b2; } Net;
static size_t weights(const Net *n) { return (size_t)n->h * (n->k + 2) + 1; }
static void point(Net *n, float *p) { n->w1 = p; n->b1 = p + (size_t)n->h * n->k; n->w2 = n->b1 + n->h; n->b2 = n->w2 + n->h; }

static double logloss(double z, double y) { return fmax(z, 0) - z * y + log1p(exp(-fabs(z))); }

static void hidden(const Net *n, int B, const float *z, float *a, float *out) {
  mul_abt(B, n->h, n->k, z, n->w1, a);
  activate(0, n->b1, B, n->h, a);
  for (int i = 0; i < B; i++) {
    double s = *n->b2;
    const float *r = a + (size_t)i * n->h;
    for (int j = 0; j < n->h; j++) s += (double)r[j] * n->w2[j];
    out[i] = (float)s;
  }
}

// The answers of a network (its logits) to many rows.
static void answers(const Net *n, const Rows *r, const float *mean, const float *sd, float clip, float *out) {
  int B = 1024;
  float *z = take((size_t)B * n->k), *a = take((size_t)B * n->h);
  for (size_t at = 0; at < r->n; at += B) {
    int b = r->n - at < (size_t)B ? (int)(r->n - at) : B;
    for (int i = 0; i < b; i++) { row(r, at + i, z + (size_t)i * n->k); scale(mean, sd, clip, n->k, z + (size_t)i * n->k); }
    hidden(n, b, z, a, out + at);
  }
  enif_free(z); enif_free(a);
}

static double judged(const Net *n, const Rows *r, const float *y, const float *mean, const float *sd, float clip, float *out) {
  double s = 0;
  answers(n, r, mean, sd, clip, out);
  for (size_t i = 0; i < r->n; i++) s += logloss(out[i], y[i]);
  return r->n ? s / r->n : 0;
}

static int read_net(ErlNifEnv *env, const ERL_NIF_TERM shape_t, const ERL_NIF_TERM net_t, Net *n, Buf p[6]) {
  int arity;
  const ERL_NIF_TERM *shape, *net;
  if (!enif_get_tuple(env, shape_t, &arity, &shape) || arity != 2 || !enif_get_int(env, shape[0], &n->k) ||
      !enif_get_int(env, shape[1], &n->h) || n->k < 1 || n->k > MAX_SIDE || n->h < 1 || n->h > MAX_SIDE ||
      !enif_get_tuple(env, net_t, &arity, &net) || arity != 6)
    return 0;
  size_t need[6] = {n->k, n->k, (size_t)n->h * n->k, n->h, n->h, 1};
  for (int i = 0; i < 6; i++) if (!floats(env, net[i], need[i], 0, &p[i])) return 0;
  return 1;
}

// score(rows, half, {k, h}, clip, {mean, sd, w1, b1, w2, b2}): the logits, a binary of floats.
TERM score(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) {
  Net n; Buf p[6]; Rows r; int half; double clip;
  if (!enif_get_int(env, argv[1], &half) || !enif_get_double(env, argv[3], &clip) ||
      !read_net(env, argv[2], argv[4], &n, p) || !rows(env, argv[0], n.k, half, &r)) return enif_make_badarg(env);
  n.w1 = p[2].p; n.b1 = p[3].p; n.w2 = p[4].p; n.b2 = p[5].p;
  single_thread();
  float *out = take(r.n);
  answers(&n, &r, p[0].p, p[1].p, (float)clip, out);
  for (size_t i = 0; i < r.n; i++) if (!isfinite(out[i])) out[i] = 0;
  ERL_NIF_TERM t = binary(env, out, r.n);
  enif_free(out); enif_free(r.at);
  return t;
}

static inline uint64_t rnd(uint64_t *s) { *s ^= *s << 13; *s ^= *s >> 7; *s ^= *s << 17; return *s; }

// fit(rows, y, held rows, held y, half, {k, h}, clip, {mean, sd, w1, b1, w2, b2}, dear,
//     {rate, decay, batch, every, patience, slower, steps, seed}):
// Adam with the weights shrinking by themselves (`decay` times the rate a step, each input's `dear` times as fast), a
// running average of the weights judged on the held rows every `every` steps; after `patience` judgements without gain
// it goes on from the best at a fifth of the rate, `slower` times, then stops. {w1, b1, w2, b2, before, after, at step,
// steps} of the best, or :diverged.
TERM fit(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) {
  Net n, avg, judge; Buf p[6], y, yh, dear; Rows r = {0}, q = {0};
  int half, arity, batch, every, patience, slower, steps; ErlNifUInt64 seed; double clip_, rate, decay;
  const ERL_NIF_TERM *o;
  if (!enif_get_int(env, argv[4], &half) || !enif_get_double(env, argv[6], &clip_) ||
      !read_net(env, argv[5], argv[7], &n, p) || !floats(env, argv[8], n.k, 1, &dear) ||
      !enif_get_tuple(env, argv[9], &arity, &o) || arity != 8 || !enif_get_double(env, o[0], &rate) ||
      !enif_get_double(env, o[1], &decay) || !enif_get_int(env, o[2], &batch) || !enif_get_int(env, o[3], &every) ||
      !enif_get_int(env, o[4], &patience) || !enif_get_int(env, o[5], &slower) || !enif_get_int(env, o[6], &steps) ||
      !enif_get_uint64(env, o[7], &seed) || batch < 1 || batch > 65536 || every < 1 || patience < 1 || steps < 0)
    return enif_make_badarg(env);
  if (!rows(env, argv[0], n.k, half, &r) || !rows(env, argv[2], n.k, half, &q) || r.n == 0 || q.n == 0 ||
      !floats(env, argv[1], r.n, 0, &y) || !floats(env, argv[3], q.n, 0, &yh)) {
    if (r.at) enif_free(r.at);
    if (q.at) enif_free(q.at);
    return enif_make_badarg(env);
  }
  single_thread();
  int k = n.k, h = n.h, B = r.n < (size_t)batch ? (int)r.n : batch;
  float clip = (float)clip_;
  size_t N = weights(&n);
  float *P = take(N), *E = take(N), *best = take(N), *g = take(N), *m = take(N), *v = take(N);
  float *z = take((size_t)B * k), *a = take((size_t)B * h), *out = take(q.n > (size_t)B ? q.n : (size_t)B), *back = take((size_t)B * h);
  uint32_t *order = enif_alloc(sizeof(uint32_t) * r.n);
  memcpy(P, p[2].p, 4 * (size_t)h * k); memcpy(P + (size_t)h * k, p[3].p, 4 * h);
  memcpy(P + (size_t)h * (k + 1), p[4].p, 4 * h); P[N - 1] = p[5].p[0];
  memcpy(E, P, 4 * N); memcpy(best, P, 4 * N); memset(m, 0, 4 * N); memset(v, 0, 4 * N);
  point(&n, P); avg = n; point(&avg, E); judge = n; point(&judge, g);
  for (size_t i = 0; i < r.n; i++) order[i] = (uint32_t)i;
  uint64_t rs = 88172645463325252ull + seed * 7919ull;
  for (int i = 0; i < 9; i++) rnd(&rs);

  double before = judged(&n, &q, yh.p, p[0].p, p[1].p, clip, out), least = before, p1 = 1, p2 = 1;
  size_t pos = r.n;
  int at = 0, waited = 0, slowed = 0, t, ok = isfinite(before);
  for (t = 1; ok && t <= steps; t++) {
    if (pos + B > r.n) {
      for (size_t i = r.n - 1; i > 0; i--) { size_t j = rnd(&rs) % (i + 1); uint32_t x = order[i]; order[i] = order[j]; order[j] = x; }
      pos = 0;
    }
    for (int i = 0; i < B; i++) { row(&r, order[pos + i], z + (size_t)i * k); scale(p[0].p, p[1].p, clip, k, z + (size_t)i * k); }
    hidden(&n, B, z, a, out);
    double sum = 0;
    float *gb1 = g + (size_t)h * k, *gw2 = gb1 + h;
    memset(gb1, 0, 4 * (2 * (size_t)h + 1));
    for (int i = 0; i < B; i++) {
      float d = (1 / (1 + expf(-out[i])) - y.p[order[pos + i]]) / B;
      const float *ai = a + (size_t)i * h; float *bi = back + (size_t)i * h;
      sum += d;
      for (int j = 0; j < h; j++) { gw2[j] += d * ai[j]; bi[j] = ai[j] > 0 ? d * n.w2[j] : 0; gb1[j] += bi[j]; }
    }
    g[N - 1] = (float)sum;
    mul_gta(B, h, k, back, z, g);
    pos += B;
    p1 *= .9; p2 *= .999;
    float s1 = (float)(rate * sqrt(1 - p2) / (1 - p1)), keep = (float)fmin(0.998, (1. + t) / (10 + t)), in = 1 - keep;
    for (size_t i = 0; i < N; i++) {
      float gi = g[i];
      m[i] = .9f * m[i] + .1f * gi; v[i] = .999f * v[i] + .001f * gi * gi;
      P[i] -= s1 * m[i] / (sqrtf(v[i]) + 1e-8f);
    }
    if (decay > 0) {
      float s = (float)(1 - rate * decay);
      if (dear.p) {
        for (int j = 0; j < h; j++) for (int i = 0; i < k; i++) P[(size_t)j * k + i] *= fmaxf(0, (float)(1 - rate * decay * dear.p[i]));
      } else for (size_t i = 0; i < (size_t)h * k; i++) P[i] *= s;
      for (int j = 0; j < h; j++) n.w2[j] *= s;
    }
    for (size_t i = 0; i < N; i++) E[i] = keep * E[i] + in * P[i];
    if (t % every == 0 || t == steps) {
      double l = judged(&avg, &q, yh.p, p[0].p, p[1].p, clip, out);
      if (!isfinite(l)) { ok = at > 0; break; }
      if (l < least - 2e-5) { least = l; at = t; waited = 0; memcpy(best, E, 4 * N); }
      else if (++waited >= patience) {
        if (slowed >= slower) { t++; break; }
        slowed++; rate *= .2; waited = 0;
        memcpy(P, best, 4 * N); memcpy(E, best, 4 * N);
      }
    }
  }
  for (size_t i = 0; ok && i < N; i++) ok = isfinite(best[i]);
  ERL_NIF_TERM result = ok ? enif_make_tuple8(env, binary(env, best, (size_t)h * k), binary(env, best + (size_t)h * k, h),
      binary(env, best + (size_t)h * (k + 1), h), binary(env, best + N - 1, 1), enif_make_double(env, before),
      enif_make_double(env, least), enif_make_int(env, at), enif_make_int(env, t - 1)) : enif_make_atom(env, "diverged");
  enif_free(P); enif_free(E); enif_free(best); enif_free(g); enif_free(m); enif_free(v); enif_free(z); enif_free(a);
  enif_free(out); enif_free(back); enif_free(order); enif_free(r.at); enif_free(q.at);
  return result;
}

// half(floats, back?): 32-bit floats as 16-bit ones, or back.
TERM half(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) {
  ErlNifBinary b; int back; ERL_NIF_TERM t;
#if defined(__aarch64__) || defined(__arm__)
  typedef __fp16 H;
#else
  typedef _Float16 H;
#endif
  if (!enif_inspect_binary(env, argv[0], &b) || !enif_get_int(env, argv[1], &back) || b.size % (back ? 2 : 4)) return enif_make_badarg(env);
  if (back) {
    size_t n = b.size / 2; float *to = (float *)enif_make_new_binary(env, n * 4, &t); const H *x = (const H *)b.data;
    for (size_t i = 0; i < n; i++) to[i] = x[i];
  } else {
    size_t n = b.size / 4; H *to = (H *)enif_make_new_binary(env, n * 2, &t); const float *x = (const float *)b.data;
    for (size_t i = 0; i < n; i++) to[i] = (H)(x[i] > 65504 ? 65504 : x[i] < -65504 ? -65504 : x[i]);
  }
  return t;
}

// --- Networks that also read objects one by one (Doppelgang.Objects). Every row of a position is a list of objects: a
// group, how many there are, its card (by hash) and facts {place, value}. An object's facts are summed up in e units
// (ReLU), the units summed over each of G groups (times the group's scale), and for the first M groups also their most; these
// (G + M) * e numbers are more inputs of the hidden layer, with the weights W.
#if defined(__aarch64__) || defined(__arm__)
typedef __fp16 Half;
#else
typedef _Float16 Half;
#endif
typedef struct { uint16_t at; Half v; } Fact;
typedef struct { uint8_t group, times; uint16_t n; uint32_t card; } Head;
typedef struct { const unsigned char *p[2]; size_t n[2]; } Blob;
typedef struct { Blob *at; size_t n; } Blobs;
typedef struct { uint32_t hash; const Fact *f; int n; } Part;
typedef struct { Part *at; int n; int *slot; uint32_t mask; } Parts;
typedef struct { int d, e, G, M; float *E, *b, *W; const float *scale; } Set;

static int pools(const Set *s) { return (s->G + s->M) * s->e; }

// Every object of a blob is whole and its places and group are there.
static int sound(const unsigned char *p, size_t n, int d, int G) {
  size_t i = 0;
  while (i < n) {
    if (n - i < sizeof(Head)) return 0;
    const Head *o = (const Head *)(p + i);
    i += sizeof(Head);
    if (o->group >= G || (n - i) / sizeof(Fact) < o->n) return 0;
    const Fact *f = (const Fact *)(p + i);
    for (int j = 0; j < o->n; j++) if (f[j].at >= d) return 0;
    i += (size_t)o->n * sizeof(Fact);
  }
  return 1;
}

// A list with an element a row: a binary, or a list of two.
static int blobs(ErlNifEnv *env, ERL_NIF_TERM list, size_t n, int d, int G, Blobs *out) {
  unsigned len;
  ERL_NIF_TERM l = list, head, a, more;
  ErlNifBinary b;
  out->at = NULL; out->n = 0;
  if (!enif_get_list_length(env, list, &len) || len != n) return 0;
  out->at = enif_alloc(sizeof(Blob) * (n ? n : 1)); out->n = n;
  for (size_t i = 0; enif_get_list_cell(env, l, &head, &l); i++) {
    Blob *at = &out->at[i];
    memset(at, 0, sizeof *at);
    for (int j = 0; j < 2; j++) {
      if (enif_is_binary(env, head)) { a = head; more = 0; }
      else if (enif_get_list_cell(env, head, &a, &more)) ;
      else break;
      if (!enif_inspect_binary(env, a, &b) || !sound(b.data, b.size, d, G)) return 0;
      at->p[j] = b.data; at->n[j] = b.size;
      if (!more) break;
      head = more;
    }
  }
  return 1;
}

static int find(const Parts *c, uint32_t hash) {
  for (uint32_t i = (hash * 2654435761u) & c->mask;; i = (i + 1) & c->mask) {
    if (c->slot[i] < 0) return -1;
    if (c->at[c->slot[i]].hash == hash) return c->slot[i];
  }
}

static void forget(Parts *c) { if (c->at) enif_free(c->at); if (c->slot) enif_free(c->slot); c->at = NULL; c->slot = NULL; }

// [{hash, facts}]
static int parts(ErlNifEnv *env, ERL_NIF_TERM list, int d, Parts *c) {
  unsigned len, size = 16;
  ERL_NIF_TERM l = list, head;
  c->at = NULL; c->slot = NULL; c->n = 0;
  if (!enif_get_list_length(env, list, &len)) return 0;
  while (size < 2 * len) size *= 2;
  c->mask = size - 1;
  c->at = enif_alloc(sizeof(Part) * (len ? len : 1)); c->slot = enif_alloc(sizeof(int) * size);
  for (unsigned i = 0; i < size; i++) c->slot[i] = -1;
  while (enif_get_list_cell(env, l, &head, &l)) {
    int arity; const ERL_NIF_TERM *t; unsigned hash; ErlNifBinary b;
    if (!enif_get_tuple(env, head, &arity, &t) || arity != 2 || !enif_get_uint(env, t[0], &hash) ||
        !enif_inspect_binary(env, t[1], &b) || b.size % sizeof(Fact)) return 0;
    const Fact *f = (const Fact *)b.data;
    int n = (int)(b.size / sizeof(Fact));
    for (int j = 0; j < n; j++) if (f[j].at >= d) return 0;
    if (find(c, hash) >= 0) continue;
    uint32_t i = (hash * 2654435761u) & c->mask;
    while (c->slot[i] >= 0) i = (i + 1) & c->mask;
    c->slot[i] = c->n; c->at[c->n++] = (Part){hash, f, n};
  }
  return 1;
}

static inline void add(const float *E, int e, const Fact *f, int n, float *a) {
  for (int i = 0; i < n; i++) {
    const float *w = E + (size_t)f[i].at * e; float v = f[i].v;
    for (int j = 0; j < e; j++) a[j] += v * w[j];
  }
}

// What every card's facts come to.
static void said(const Set *s, const Parts *c, float *S) {
  memset(S, 0, sizeof(float) * (size_t)c->n * s->e);
  for (int i = 0; i < c->n; i++) add(s->E, s->e, c->at[i].f, c->at[i].n, S + (size_t)i * s->e);
}

static inline void pooled(const Set *s, int group, float times, const float *a, int number, float *P, int *top) {
  float by = times * s->scale[group], *sum = P + (size_t)group * s->e;
  for (int j = 0; j < s->e; j++) if (a[j] > 0) sum[j] += by * a[j];
  if (group < s->M) {
    float *most = P + (size_t)(s->G + group) * s->e;
    for (int j = 0; j < s->e; j++) if (a[j] > most[j]) { most[j] = a[j]; if (top) top[group * s->e + j] = number; }
  }
}

static void pool(const Set *s, const Parts *c, const float *S, const Blob *b, float *P, int *top) {
  float a[256];
  int number = 0;
  memset(P, 0, sizeof(float) * pools(s));
  for (int part = 0; part < 2; part++)
    for (size_t i = 0; i < b->n[part]; number++) {
      const Head *o = (const Head *)(b->p[part] + i);
      int card = o->card ? find(c, o->card) : -1;
      memcpy(a, s->b, sizeof(float) * s->e);
      if (card >= 0) { const float *x = S + (size_t)card * s->e; for (int j = 0; j < s->e; j++) a[j] += x[j]; }
      add(s->E, s->e, (const Fact *)(o + 1), o->n, a);
      pooled(s, o->group, o->times, a, number, P, top);
      i += sizeof(Head) + (size_t)o->n * sizeof(Fact);
    }
}

// The other way: what the pools should have been more of (D), at the facts (gE, gb) and the cards (gS).
static void unpool(const Set *s, const Parts *c, const float *S, const Blob *b, const float *D, const int *top, float *gE, float *gb, float *gS) {
  float a[256], d[256];
  int number = 0, e = s->e;
  for (int part = 0; part < 2; part++)
    for (size_t i = 0; i < b->n[part]; number++) {
      const Head *o = (const Head *)(b->p[part] + i);
      const Fact *f = (const Fact *)(o + 1);
      int card = o->card ? find(c, o->card) : -1;
      memcpy(a, s->b, sizeof(float) * e);
      if (card >= 0) { const float *x = S + (size_t)card * e; for (int j = 0; j < e; j++) a[j] += x[j]; }
      add(s->E, e, f, o->n, a);
      float by = o->times * s->scale[o->group];
      const float *sum = D + (size_t)o->group * e, *most = D + (size_t)(s->G + o->group) * e;
      for (int j = 0; j < e; j++) {
        d[j] = a[j] > 0 ? by * sum[j] : 0;
        if (o->group < s->M && a[j] > 0 && top[o->group * e + j] == number) d[j] += most[j];
        gb[j] += d[j];
      }
      if (card >= 0) { float *x = gS + (size_t)card * e; for (int j = 0; j < e; j++) x[j] += d[j]; }
      for (int k = 0; k < o->n; k++) { float *w = gE + (size_t)f[k].at * e, v = f[k].v; for (int j = 0; j < e; j++) w[j] += v * d[j]; }
      i += sizeof(Head) + (size_t)o->n * sizeof(Fact);
    }
}

// {k, h, d, e, G, M}, and {embed (d x e), bias (e), w (h x (G + M) e), scale (G)}.
static int read_set(ErlNifEnv *env, ERL_NIF_TERM shape_t, ERL_NIF_TERM net_t, ERL_NIF_TERM set_t, Net *n, Buf p[6], Set *s, Buf q[4]) {
  int arity; const ERL_NIF_TERM *shape, *set;
  if (!enif_get_tuple(env, shape_t, &arity, &shape) || arity != 6 || !enif_get_int(env, shape[2], &s->d) ||
      !enif_get_int(env, shape[3], &s->e) || !enif_get_int(env, shape[4], &s->G) || !enif_get_int(env, shape[5], &s->M) ||
      s->d < 1 || s->d > MAX_SIDE || s->e < 1 || s->e > 256 || s->G < 1 || s->G > 256 || s->M < 0 || s->M > s->G ||
      !read_net(env, enif_make_tuple2(env, shape[0], shape[1]), net_t, n, p) ||
      !enif_get_tuple(env, set_t, &arity, &set) || arity != 4) return 0;
  size_t need[4] = {(size_t)s->d * s->e, s->e, (size_t)n->h * pools(s), s->G};
  for (int i = 0; i < 4; i++) if (!floats(env, set[i], need[i], 0, &q[i])) return 0;
  n->w1 = p[2].p; n->b1 = p[3].p; n->w2 = p[4].p; n->b2 = p[5].p;
  s->E = q[0].p; s->b = q[1].p; s->W = q[2].p; s->scale = q[3].p;
  return 1;
}

// set_says(x, [{group, times, hash, card's facts, facts now}], shape, clip, net, set): the logit of one position or option.
TERM set_says(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) {
  Net n; Set s; Buf p[6], q[4]; double clip, v; ErlNifSInt64 whole; ERL_NIF_TERM l = argv[0], head, result;
  float a[256];
  if (!enif_get_double(env, argv[3], &clip) || !read_set(env, argv[2], argv[4], argv[5], &n, p, &s, q)) return enif_make_badarg(env);
  int Q = pools(&s), i = 0, number = 0;
  float *z = take(n.k), *P = take(Q), *A = take(n.h), *R = take(n.h);
  memset(P, 0, sizeof(float) * Q);
  while (i < n.k && enif_get_list_cell(env, l, &head, &l)) {
    if (enif_get_double(env, head, &v)) z[i++] = held(v);
    else if (enif_get_int64(env, head, &whole)) z[i++] = held((double)whole);
    else goto bad;
  }
  if (i != n.k) goto bad;
  for (l = argv[1]; enif_get_list_cell(env, l, &head, &l); number++) {
    int arity, group, times; const ERL_NIF_TERM *t; ErlNifBinary b;
    if (!enif_get_tuple(env, head, &arity, &t) || arity != 5 || !enif_get_int(env, t[0], &group) ||
        !enif_get_int(env, t[1], &times) || group < 0 || group >= s.G) goto bad;
    memcpy(a, s.b, sizeof(float) * s.e);
    for (int j = 3; j < 5; j++) {
      if (!enif_inspect_binary(env, t[j], &b) || b.size % sizeof(Fact)) goto bad;
      const Fact *f = (const Fact *)b.data; int m = (int)(b.size / sizeof(Fact));
      for (int x = 0; x < m; x++) if (f[x].at >= s.d) goto bad;
      add(s.E, s.e, f, m, a);
    }
    pooled(&s, group, times, a, number, P, NULL);
  }
  single_thread();
  scale(p[0].p, p[1].p, (float)clip, n.k, z);
  mul_abt(1, n.h, n.k, z, n.w1, A);
  mul_abt(1, n.h, Q, P, s.W, R);
  double out = *n.b2;
  for (int j = 0; j < n.h; j++) { float x = A[j] + R[j] + n.b1[j]; if (x > 0) out += (double)x * n.w2[j]; }
  result = enif_make_double(env, isfinite(out) ? out : 0.0);
  goto done;
bad:
  result = enif_make_badarg(env);
done:
  enif_free(z); enif_free(P); enif_free(A); enif_free(R);
  return result;
}

static void set_hidden(const Net *n, const Set *s, int B, const float *z, const float *P, float *a, float *r, float *out) {
  int h = n->h;
  mul_abt(B, h, n->k, z, n->w1, a);
  mul_abt(B, h, pools(s), P, s->W, r);
  for (size_t i = 0; i < (size_t)B * h; i++) a[i] += r[i];
  activate(0, n->b1, B, h, a);
  for (int i = 0; i < B; i++) {
    double o = *n->b2; const float *x = a + (size_t)i * h;
    for (int j = 0; j < h; j++) o += (double)x[j] * n->w2[j];
    out[i] = (float)o;
  }
}

static void set_answers(const Net *n, const Set *s, const Parts *c, const Rows *r, const Blobs *o, const float *mean, const float *sd, float clip, float *out) {
  int B = 512, Q = pools(s);
  float *z = take((size_t)B * n->k), *a = take((size_t)B * n->h), *b = take((size_t)B * n->h), *P = take((size_t)B * Q);
  float *S = take((size_t)c->n * s->e);
  said(s, c, S);
  for (size_t at = 0; at < r->n; at += B) {
    int m = r->n - at < (size_t)B ? (int)(r->n - at) : B;
    for (int i = 0; i < m; i++) {
      row(r, at + i, z + (size_t)i * n->k); scale(mean, sd, clip, n->k, z + (size_t)i * n->k);
      pool(s, c, S, &o->at[at + i], P + (size_t)i * Q, NULL);
    }
    set_hidden(n, s, m, z, P, a, b, out + at);
  }
  enif_free(z); enif_free(a); enif_free(b); enif_free(P); enif_free(S);
}

// set_score({rows, blobs}, half, cards, shape, clip, net, set): the logits, a binary of floats.
TERM set_score(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) {
  Net n; Set s; Buf p[6], q[4]; Rows r = {0}; Blobs o = {0}; Parts c = {0}; int half, arity; double clip;
  const ERL_NIF_TERM *x; ERL_NIF_TERM t;
  if (!enif_get_tuple(env, argv[0], &arity, &x) || arity != 2 || !enif_get_int(env, argv[1], &half) ||
      !enif_get_double(env, argv[4], &clip) || !read_set(env, argv[3], argv[5], argv[6], &n, p, &s, q)) return enif_make_badarg(env);
  if (!rows(env, x[0], n.k, half, &r) || !blobs(env, x[1], r.n, s.d, s.G, &o) || !parts(env, argv[2], s.d, &c)) t = enif_make_badarg(env);
  else {
    single_thread();
    float *out = take(r.n);
    set_answers(&n, &s, &c, &r, &o, p[0].p, p[1].p, (float)clip, out);
    for (size_t i = 0; i < r.n; i++) if (!isfinite(out[i])) out[i] = 0;
    t = binary(env, out, r.n);
    enif_free(out);
  }
  if (r.at) enif_free(r.at);
  if (o.at) enif_free(o.at);
  forget(&c);
  return t;
}

// The weights of both parts in one piece: w1, b1, w2, b2, W, E, b.
static void set_point(Net *n, Set *s, float *p) {
  point(n, p); s->W = p + weights(n); s->E = s->W + (size_t)n->h * pools(s); s->b = s->E + (size_t)s->d * s->e;
}

static double set_judged(const Net *n, const Set *s, const Parts *c, const Rows *r, const Blobs *o, const float *y, const float *mean, const float *sd, float clip, float *out) {
  double l = 0;
  set_answers(n, s, c, r, o, mean, sd, clip, out);
  for (size_t i = 0; i < r->n; i++) l += logloss(out[i], y[i]);
  return r->n ? l / r->n : 0;
}

// set_fit({rows, y, blobs}, {held rows, held y, held blobs}, half, cards, shape, clip, net, set, dear, opts): as fit, both parts
// together. {{w1, b1, w2, b2}, {embed, bias, w}, before, after, at step, steps} or :diverged.
TERM set_fit(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) {
  Net n, avg; Set s, sa; Buf p[6], q[4], y, yh, dear; Rows r = {0}, u = {0}; Blobs o = {0}, uo = {0}; Parts c = {0};
  int half, arity, batch, every, patience, slower, steps; ErlNifUInt64 seed; double clip_, rate, decay;
  const ERL_NIF_TERM *ra, *ua, *w;
  if (!enif_get_tuple(env, argv[0], &arity, &ra) || arity != 3 || !enif_get_tuple(env, argv[1], &arity, &ua) || arity != 3 ||
      !enif_get_int(env, argv[2], &half) || !enif_get_double(env, argv[5], &clip_) ||
      !read_set(env, argv[4], argv[6], argv[7], &n, p, &s, q) || !floats(env, argv[8], n.k, 1, &dear) ||
      !enif_get_tuple(env, argv[9], &arity, &w) || arity != 8 || !enif_get_double(env, w[0], &rate) ||
      !enif_get_double(env, w[1], &decay) || !enif_get_int(env, w[2], &batch) || !enif_get_int(env, w[3], &every) ||
      !enif_get_int(env, w[4], &patience) || !enif_get_int(env, w[5], &slower) || !enif_get_int(env, w[6], &steps) ||
      !enif_get_uint64(env, w[7], &seed) || batch < 1 || batch > 65536 || every < 1 || patience < 1 || steps < 0)
    return enif_make_badarg(env);
  if (!rows(env, ra[0], n.k, half, &r) || !rows(env, ua[0], n.k, half, &u) || r.n == 0 || u.n == 0 ||
      !floats(env, ra[1], r.n, 0, &y) || !floats(env, ua[1], u.n, 0, &yh) || !blobs(env, ra[2], r.n, s.d, s.G, &o) ||
      !blobs(env, ua[2], u.n, s.d, s.G, &uo) || !parts(env, argv[3], s.d, &c)) {
    if (r.at) enif_free(r.at);
    if (u.at) enif_free(u.at);
    if (o.at) enif_free(o.at);
    if (uo.at) enif_free(uo.at);
    forget(&c);
    return enif_make_badarg(env);
  }
  single_thread();
  int k = n.k, h = n.h, B = r.n < (size_t)batch ? (int)r.n : batch, Q = pools(&s), e = s.e;
  float clip = (float)clip_;
  size_t first = weights(&n), nW = (size_t)h * Q, nE = (size_t)s.d * e, N = first + nW + nE + e;
  float *P = take(N), *E = take(N), *best = take(N), *g = take(N), *m = take(N), *v = take(N);
  float *z = take((size_t)B * k), *a = take((size_t)B * h), *ab = take((size_t)B * h), *back = take((size_t)B * h);
  float *pl = take((size_t)B * Q), *D = take((size_t)B * Q), *S = take((size_t)c.n * e), *gS = take((size_t)c.n * e);
  float *out = take(u.n > (size_t)B ? u.n : (size_t)B);
  int *top = enif_alloc(sizeof(int) * ((size_t)B * s.M * e + 1));
  uint32_t *order = enif_alloc(sizeof(uint32_t) * r.n);
  memcpy(P, p[2].p, 4 * (size_t)h * k); memcpy(P + (size_t)h * k, p[3].p, 4 * h);
  memcpy(P + (size_t)h * (k + 1), p[4].p, 4 * h); P[first - 1] = p[5].p[0];
  memcpy(P + first, q[2].p, 4 * nW); memcpy(P + first + nW, q[0].p, 4 * nE); memcpy(P + first + nW + nE, q[1].p, 4 * e);
  memcpy(E, P, 4 * N); memcpy(best, P, 4 * N); memset(m, 0, 4 * N); memset(v, 0, 4 * N);
  // A part that says nothing yet begins with what these rows know: a fact that never came up stays without weight, so that
  // it says nothing of its own when it does.
  size_t set_ = 0;
  while (set_ < nW && q[2].p[set_] == 0) set_++;
  if (set_ == nW) {
    unsigned char *known = enif_alloc(s.d);
    memset(known, 0, s.d);
    for (int i = 0; i < c.n; i++) for (int j = 0; j < c.at[i].n; j++) known[c.at[i].f[j].at] = 1;
    for (size_t i = 0; i < r.n; i++) for (int j = 0; j < 2; j++) for (size_t x = 0; x < o.at[i].n[j];) {
      const Head *b = (const Head *)(o.at[i].p[j] + x); const Fact *f = (const Fact *)(b + 1);
      for (int l = 0; l < b->n; l++) known[f[l].at] = 1;
      x += sizeof(Head) + (size_t)b->n * sizeof(Fact);
    }
    for (int i = 0; i < s.d; i++) if (!known[i]) memset(P + first + nW + (size_t)i * e, 0, 4 * e);
    memcpy(E, P, 4 * N); memcpy(best, P, 4 * N);
    enif_free(known);
  }
  avg = n; sa = s; set_point(&n, &s, P); set_point(&avg, &sa, E);
  for (size_t i = 0; i < r.n; i++) order[i] = (uint32_t)i;
  uint64_t rs = 88172645463325252ull + seed * 7919ull;
  for (int i = 0; i < 9; i++) rnd(&rs);

  double before = set_judged(&n, &s, &c, &u, &uo, yh.p, p[0].p, p[1].p, clip, out), least = before, p1 = 1, p2 = 1;
  size_t pos = r.n;
  int at = 0, waited = 0, slowed = 0, t, ok = isfinite(before);
  for (t = 1; ok && t <= steps; t++) {
    if (pos + B > r.n) {
      for (size_t i = r.n - 1; i > 0; i--) { size_t j = rnd(&rs) % (i + 1); uint32_t x = order[i]; order[i] = order[j]; order[j] = x; }
      pos = 0;
    }
    said(&s, &c, S);
    for (int i = 0; i < B; i++) {
      uint32_t x = order[pos + i];
      row(&r, x, z + (size_t)i * k); scale(p[0].p, p[1].p, clip, k, z + (size_t)i * k);
      pool(&s, &c, S, &o.at[x], pl + (size_t)i * Q, top + (size_t)i * s.M * e);
    }
    set_hidden(&n, &s, B, z, pl, a, ab, out);
    double sum = 0;
    memset(g, 0, 4 * N); memset(gS, 0, 4 * (size_t)c.n * e);
    float *gb1 = g + (size_t)h * k, *gw2 = gb1 + h, *gW = g + first, *gE = gW + nW, *gb = gE + nE;
    for (int i = 0; i < B; i++) {
      float d = (1 / (1 + expf(-out[i])) - y.p[order[pos + i]]) / B;
      const float *ai = a + (size_t)i * h; float *bi = back + (size_t)i * h;
      sum += d;
      for (int j = 0; j < h; j++) { gw2[j] += d * ai[j]; bi[j] = ai[j] > 0 ? d * n.w2[j] : 0; gb1[j] += bi[j]; }
    }
    g[first - 1] = (float)sum;
    mul_gta(B, h, k, back, z, g);
    mul_gta(B, h, Q, back, pl, gW);
#ifdef BLAS
    cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, B, Q, h, 1, back, h, s.W, Q, 0, D, Q);
#else
    memset(D, 0, 4 * (size_t)B * Q);
    for (int i = 0; i < B; i++) for (int j = 0; j < h; j++) { float x = back[(size_t)i * h + j]; if (x != 0) for (int l = 0; l < Q; l++) D[(size_t)i * Q + l] += x * s.W[(size_t)j * Q + l]; }
#endif
    for (int i = 0; i < B; i++) unpool(&s, &c, S, &o.at[order[pos + i]], D + (size_t)i * Q, top + (size_t)i * s.M * e, gE, gb, gS);
    for (int i = 0; i < c.n; i++) {
      const float *x = gS + (size_t)i * e;
      for (int f = 0; f < c.at[i].n; f++) { float *to = gE + (size_t)c.at[i].f[f].at * e, by = c.at[i].f[f].v; for (int j = 0; j < e; j++) to[j] += by * x[j]; }
    }
    pos += B;
    p1 *= .9; p2 *= .999;
    float s1 = (float)(rate * sqrt(1 - p2) / (1 - p1)), keep = (float)fmin(0.998, (1. + t) / (10 + t)), in = 1 - keep;
    for (size_t i = 0; i < N; i++) {
      float gi = g[i];
      m[i] = .9f * m[i] + .1f * gi; v[i] = .999f * v[i] + .001f * gi * gi;
      P[i] -= s1 * m[i] / (sqrtf(v[i]) + 1e-8f);
    }
    if (decay > 0) {
      float by = (float)(1 - rate * decay);
      if (dear.p) {
        for (int j = 0; j < h; j++) for (int i = 0; i < k; i++) P[(size_t)j * k + i] *= fmaxf(0, (float)(1 - rate * decay * dear.p[i]));
      } else for (size_t i = 0; i < (size_t)h * k; i++) P[i] *= by;
      for (int j = 0; j < h; j++) n.w2[j] *= by;
      for (size_t i = 0; i < nW + nE; i++) s.W[i] *= by;
    }
    for (size_t i = 0; i < N; i++) E[i] = keep * E[i] + in * P[i];
    if (t % every == 0 || t == steps) {
      double l = set_judged(&avg, &sa, &c, &u, &uo, yh.p, p[0].p, p[1].p, clip, out);
      if (!isfinite(l)) { ok = at > 0; break; }
      if (l < least - 2e-5) { least = l; at = t; waited = 0; memcpy(best, E, 4 * N); }
      else if (++waited >= patience) {
        if (slowed >= slower) { t++; break; }
        slowed++; rate *= .2; waited = 0;
        memcpy(P, best, 4 * N); memcpy(E, best, 4 * N);
      }
    }
  }
  for (size_t i = 0; ok && i < N; i++) ok = isfinite(best[i]);
  ERL_NIF_TERM result = ok ? enif_make_tuple6(env,
      enif_make_tuple4(env, binary(env, best, (size_t)h * k), binary(env, best + (size_t)h * k, h), binary(env, best + (size_t)h * (k + 1), h), binary(env, best + first - 1, 1)),
      enif_make_tuple3(env, binary(env, best + first + nW, nE), binary(env, best + first + nW + nE, e), binary(env, best + first, nW)),
      enif_make_double(env, before), enif_make_double(env, least), enif_make_int(env, at), enif_make_int(env, t - 1))
    : enif_make_atom(env, "diverged");
  enif_free(P); enif_free(E); enif_free(best); enif_free(g); enif_free(m); enif_free(v); enif_free(z); enif_free(a); enif_free(ab);
  enif_free(back); enif_free(pl); enif_free(D); enif_free(S); enif_free(gS); enif_free(out); enif_free(top); enif_free(order);
  enif_free(r.at); enif_free(u.at); enif_free(o.at); enif_free(uo.at); forget(&c);
  return result;
}

// set_cards(blobs): the hashes of the cards in a list of blobs, each once.
TERM set_cards(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) {
  ERL_NIF_TERM l = argv[0], head, list = enif_make_list(env, 0);
  size_t size = 1024, n = 0;
  uint32_t *seen = enif_alloc(4 * size);
  memset(seen, 0, 4 * size);
  while (enif_get_list_cell(env, l, &head, &l)) {
    ErlNifBinary b; ERL_NIF_TERM a = head, more = 0;
    for (int j = 0; j < 2; j++) {
      if (!enif_is_binary(env, a) && !enif_get_list_cell(env, a, &a, &more)) break;
      if (!enif_inspect_binary(env, a, &b) || !sound(b.data, b.size, 65536, 256)) { enif_free(seen); return enif_make_badarg(env); }
      for (size_t i = 0; i < b.size;) {
        const Head *o = (const Head *)(b.data + i);
        i += sizeof(Head) + (size_t)o->n * sizeof(Fact);
        if (!o->card) continue;
        uint32_t x = (o->card * 2654435761u) & (size - 1);
        while (seen[x] && seen[x] != o->card) x = (x + 1) & (size - 1);
        if (seen[x]) continue;
        seen[x] = o->card; list = enif_make_list_cell(env, enif_make_uint(env, o->card), list);
        if (2 * ++n > size) {
          uint32_t *old = seen; size_t was = size;
          size *= 2; seen = enif_alloc(4 * size); memset(seen, 0, 4 * size);
          for (size_t y = 0; y < was; y++) if (old[y]) { x = (old[y] * 2654435761u) & (size - 1); while (seen[x]) x = (x + 1) & (size - 1); seen[x] = old[y]; }
          enif_free(old);
        }
      }
      if (!more) break;
      a = more; more = 0;
    }
  }
  enif_free(seen);
  return list;
}

// --- The part of the networks before the game that reads cards one by one (Doppelgang.CardNet). An example is up to R lists of
// objects ("blobs", each group in one of them only), so what many examples share is pooled once. What it says is added to what
// was said without it (base): z = by * (base + w2 . relu(W pools + b1) + b2). Examples come in cases, each judged as a whole:
// loss 0 each a chance (target), 1 one of them is taken (target: how much each), 2 the first beats the second (the first's
// target), 3 the square of what is missing to the target.
typedef struct { Blobs b; const uint32_t *refs, *sizes; const float *base, *target, *weight; size_t n, cases, most; int R; size_t *from; } Cases;
typedef struct { int h; float *b1, *w2, *b2; } Top;
#define NO_BLOB 0xFFFFFFFFu

static void forget_cases(Cases *c) { if (c->b.at) enif_free(c->b.at); if (c->from) enif_free(c->from); c->b.at = NULL; c->from = NULL; }

// {blobs, refs, sizes, base, target, weight}
static int cases(ErlNifEnv *env, ERL_NIF_TERM t, int R, int d, int G, Cases *c) {
  int arity; const ERL_NIF_TERM *x; ErlNifBinary refs, sizes; unsigned len; Buf a, b, w;
  memset(c, 0, sizeof *c);
  c->R = R;
  if (!enif_get_tuple(env, t, &arity, &x) || arity != 6 || !enif_get_list_length(env, x[0], &len) ||
      !enif_inspect_binary(env, x[1], &refs) || !enif_inspect_binary(env, x[2], &sizes) || refs.size % (4 * (size_t)R) || sizes.size % 4) return 0;
  c->n = refs.size / (4 * (size_t)R); c->cases = sizes.size / 4;
  c->refs = (const uint32_t *)refs.data; c->sizes = (const uint32_t *)sizes.data;
  if (!blobs(env, x[0], len, d, G, &c->b)) return 0;
  for (size_t i = 0; i < c->n * R; i++) if (c->refs[i] != NO_BLOB && c->refs[i] >= len) return 0;
  c->from = enif_alloc(sizeof(size_t) * (c->cases + 1));
  size_t at = 0;
  for (size_t i = 0; i < c->cases; i++) { c->from[i] = at; at += c->sizes[i]; if (c->sizes[i] > c->most) c->most = c->sizes[i]; }
  c->from[c->cases] = at;
  if (at != c->n || !floats(env, x[3], c->n, 0, &a) || !floats(env, x[4], c->n, 0, &b) || !floats(env, x[5], c->cases, 0, &w)) return 0;
  c->base = a.p; c->target = b.p; c->weight = w.p;
  return 1;
}

// {h, d, e, G, M}, {embed, bias, W, b1, w2, b2, scale}
static int read_top(ErlNifEnv *env, ERL_NIF_TERM shape_t, ERL_NIF_TERM net_t, Set *s, Top *t, Buf q[7]) {
  int arity; const ERL_NIF_TERM *x, *w;
  if (!enif_get_tuple(env, shape_t, &arity, &x) || arity != 5 || !enif_get_int(env, x[0], &t->h) || !enif_get_int(env, x[1], &s->d) ||
      !enif_get_int(env, x[2], &s->e) || !enif_get_int(env, x[3], &s->G) || !enif_get_int(env, x[4], &s->M) || t->h < 1 || t->h > MAX_SIDE ||
      s->d < 1 || s->d > MAX_SIDE || s->e < 1 || s->e > 256 || s->G < 1 || s->G > 256 || s->M < 0 || s->M > s->G ||
      !enif_get_tuple(env, net_t, &arity, &w) || arity != 7) return 0;
  size_t need[7] = {(size_t)s->d * s->e, s->e, (size_t)t->h * pools(s), t->h, t->h, 1, s->G};
  for (int i = 0; i < 7; i++) if (!floats(env, w[i], need[i], 0, &q[i])) return 0;
  s->E = q[0].p; s->b = q[1].p; s->W = q[2].p; t->b1 = q[3].p; t->w2 = q[4].p; t->b2 = q[5].p; s->scale = q[6].p;
  return 1;
}

// Room for a few cases at a time.
typedef struct { size_t examples, pooled; float *P, *X, *A, *out; int *top; uint32_t *which, *slot; } Room;

static void room(Room *r, const Set *s, const Top *t, size_t n, size_t examples, int R, int learn) {
  size_t most = examples * R < n ? examples * R : n, Q = pools(s);
  r->examples = examples; r->P = take(most * Q); r->X = take(examples * Q); r->A = take(examples * t->h); r->out = take(examples);
  r->top = learn ? enif_alloc(sizeof(int) * (most * s->M * s->e + 1)) : NULL;
  r->which = enif_alloc(4 * (most + 1)); r->slot = enif_alloc(4 * (n + 1));
  for (size_t i = 0; i < n; i++) r->slot[i] = NO_BLOB;
}

static void no_room(Room *r) { enif_free(r->P); enif_free(r->X); enif_free(r->A); enif_free(r->out); if (r->top) enif_free(r->top); enif_free(r->which); enif_free(r->slot); }

// What the part says of the examples ids[0..m-1], each blob among them pooled once (r->which, r->slot).
static void said_of(const Set *s, const Top *t, const Parts *c, const float *S, const Cases *k, const uint32_t *ids, size_t m, Room *r) {
  int Q = pools(s), h = t->h, R = k->R;
  r->pooled = 0;
  memset(r->X, 0, sizeof(float) * m * Q);
  for (size_t i = 0; i < m; i++) for (int j = 0; j < R; j++) {
    uint32_t b = k->refs[(size_t)ids[i] * R + j];
    if (b == NO_BLOB) continue;
    if (r->slot[b] == NO_BLOB) {
      size_t at = r->pooled++;
      r->slot[b] = (uint32_t)at; r->which[at] = b;
      pool(s, c, S, &k->b.at[b], r->P + at * Q, r->top ? r->top + at * s->M * s->e : NULL);
    }
    const float *p = r->P + (size_t)r->slot[b] * Q; float *x = r->X + i * Q;
    for (int l = 0; l < Q; l++) x[l] += p[l];
  }
  for (size_t i = 0; i < r->pooled; i++) r->slot[r->which[i]] = NO_BLOB;
  if (m) mul_abt((int)m, h, Q, r->X, s->W, r->A);
  activate(0, t->b1, (int)m, h, r->A);
  for (size_t i = 0; i < m; i++) {
    double o = *t->b2; const float *a = r->A + i * h;
    for (int j = 0; j < h; j++) o += (double)a[j] * t->w2[j];
    r->out[i] = (float)o;
  }
}

// What a case's examples are told (their z) as its loss; d: how the loss grows with each z.
static double case_loss(int loss, int n, const double *z, const float *y, double *d) {
  double l = 0;
  if (loss == 0) for (int i = 0; i < n; i++) { l += logloss(z[i], y[i]) / n; d[i] = (1 / (1 + exp(-z[i])) - y[i]) / n; }
  else if (loss == 1) {
    double top = z[0], sum = 0;
    for (int i = 1; i < n; i++) top = fmax(top, z[i]);
    for (int i = 0; i < n; i++) sum += exp(z[i] - top);
    for (int i = 0; i < n; i++) { l += y[i] * (log(sum) + top - z[i]); d[i] = exp(z[i] - top) / sum - y[i]; }
  } else if (loss == 2) {
    double x = z[0] - z[1];
    l = logloss(x, y[0]); d[0] = 1 / (1 + exp(-x)) - y[0]; d[1] = -d[0];
  } else for (int i = 0; i < n; i++) { double x = z[i] - y[i]; l += x * x / n; d[i] = 2 * x / n; }
  return l;
}

// The cases in groups of so many examples; the mean loss by the cases' weights.
static double cases_judged(const Set *s, const Top *t, const Parts *c, const Cases *k, int loss, double by, Room *r, float *S, double *z, double *d, uint32_t *ids) {
  double sum = 0, all = 0;
  said(s, c, S);
  for (size_t i = 0; i < k->cases;) {
    size_t from = i, m = 0;
    while (i < k->cases && m + k->sizes[i] <= r->examples) m += k->sizes[i++];
    for (size_t j = 0; j < m; j++) ids[j] = (uint32_t)(k->from[from] + j);
    said_of(s, t, c, S, k, ids, m, r);
    for (size_t j = 0, x = from; x < i; x++) {
      int n = (int)k->sizes[x];
      for (int l = 0; l < n; l++) z[l] = by * (k->base[ids[j + l]] + r->out[j + l]);
      if (n) { sum += k->weight[x] * case_loss(loss, n, z, k->target + k->from[x], d); all += k->weight[x]; }
      j += n;
    }
  }
  return all > 0 ? sum / all : 0;
}

// cards_says(blobs, refs, R, cards, shape, net): what the part says of each example, a binary of floats.
TERM cards_says(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) {
  Set s; Top t; Buf q[7]; Parts c = {0}; Cases k; ErlNifBinary refs; unsigned len; int R; ERL_NIF_TERM result;
  memset(&k, 0, sizeof k);
  if (!enif_get_list_length(env, argv[0], &len) || !enif_inspect_binary(env, argv[1], &refs) || !enif_get_int(env, argv[2], &R) || R < 1 || R > 16 ||
      refs.size % (4 * (size_t)R) || !read_top(env, argv[4], argv[5], &s, &t, q)) return enif_make_badarg(env);
  k.R = R; k.n = refs.size / (4 * (size_t)R); k.refs = (const uint32_t *)refs.data;
  int ok = blobs(env, argv[0], len, s.d, s.G, &k.b) && parts(env, argv[3], s.d, &c);
  for (size_t i = 0; ok && i < k.n * R; i++) ok = k.refs[i] == NO_BLOB || k.refs[i] < len;
  if (!ok) result = enif_make_badarg(env);
  else {
    Room r; float *S = take((size_t)c.n * s.e), *out = take(k.n); uint32_t ids[256];
    single_thread();
    said(&s, &c, S);
    room(&r, &s, &t, len, 256, R, 0);
    for (size_t at = 0; at < k.n; at += 256) {
      size_t m = k.n - at < 256 ? k.n - at : 256;
      for (size_t i = 0; i < m; i++) ids[i] = (uint32_t)(at + i);
      said_of(&s, &t, &c, S, &k, ids, m, &r);
      for (size_t i = 0; i < m; i++) out[at + i] = isfinite(r.out[i]) ? r.out[i] : 0;
    }
    result = binary(env, out, k.n);
    no_room(&r); enif_free(S); enif_free(out);
  }
  forget_cases(&k); forget(&c);
  return result;
}

// cards_fit(taught, held, R, cards, shape, net, {loss, by}, {rate, decay, batch, every, patience, slower, steps, seed}):
// {net without its scales, loss before, after, at step, steps} or :diverged.
TERM cards_fit(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) {
  Set s, sa; Top t, ta; Buf q[7]; Parts c = {0}; Cases k, u; int R, loss, arity, batch, every, patience, slower, steps; double by, rate, decay;
  ErlNifUInt64 seed; const ERL_NIF_TERM *l, *w;
  if (!enif_get_int(env, argv[2], &R) || R < 1 || R > 16 || !read_top(env, argv[4], argv[5], &s, &t, q) ||
      !enif_get_tuple(env, argv[6], &arity, &l) || arity != 2 || !enif_get_int(env, l[0], &loss) || loss < 0 || loss > 3 || !enif_get_double(env, l[1], &by) ||
      !enif_get_tuple(env, argv[7], &arity, &w) || arity != 8 || !enif_get_double(env, w[0], &rate) ||
      !enif_get_double(env, w[1], &decay) || !enif_get_int(env, w[2], &batch) || !enif_get_int(env, w[3], &every) ||
      !enif_get_int(env, w[4], &patience) || !enif_get_int(env, w[5], &slower) || !enif_get_int(env, w[6], &steps) ||
      !enif_get_uint64(env, w[7], &seed) || batch < 1 || batch > 65536 || every < 1 || patience < 1 || steps < 0) return enif_make_badarg(env);
  memset(&u, 0, sizeof u);
  int fine = cases(env, argv[0], R, s.d, s.G, &k) && cases(env, argv[1], R, s.d, s.G, &u) && parts(env, argv[3], s.d, &c) && k.cases > 0 && u.cases > 0;
  if (loss == 2) for (size_t i = 0; fine && i < k.cases + u.cases; i++) fine = (i < k.cases ? k.sizes[i] : u.sizes[i - k.cases]) == 2;
  if (!fine) { forget_cases(&k); forget_cases(&u); forget(&c); return enif_make_badarg(env); }
  single_thread();
  int h = t.h, e = s.e, Q = pools(&s);
  size_t C = k.cases < (size_t)batch ? k.cases : (size_t)batch, B = C * (k.most ? k.most : 1), Bu = u.most > 512 ? u.most : 512, top = B > Bu ? B : Bu;
  size_t nW = (size_t)h * Q, nE = (size_t)s.d * e, N = nW + h + h + 1 + nE + e;
  float *P = take(N), *E = take(N), *best = take(N), *g = take(N), *m = take(N), *v = take(N);
  float *S = take((size_t)c.n * e), *gS = take((size_t)c.n * e), *back = take(B * h), *D = take(B * Q), *DP;
  double *z = enif_alloc(sizeof(double) * (k.most + u.most + 1)), *d = enif_alloc(sizeof(double) * (k.most + u.most + 1));
  uint32_t *ids = enif_alloc(4 * (top + 1)), *order = enif_alloc(4 * k.cases);
  Room r, ru;
  room(&r, &s, &t, k.b.n, B, R, 1); room(&ru, &s, &t, u.b.n, Bu, R, 0);
  DP = take((B * R < k.b.n ? B * R : k.b.n) * Q);
#define POINT(S_, T_, X) (S_).W = (X); (T_).b1 = (X) + nW; (T_).w2 = (X) + nW + h; (T_).b2 = (X) + nW + 2 * (size_t)h; (S_).E = (X) + nW + 2 * (size_t)h + 1; (S_).b = (S_).E + nE
  memcpy(P, q[2].p, 4 * nW); memcpy(P + nW, q[3].p, 4 * h); memcpy(P + nW + h, q[4].p, 4 * h); P[nW + 2 * (size_t)h] = q[5].p[0];
  memcpy(P + nW + 2 * (size_t)h + 1, q[0].p, 4 * nE); memcpy(P + N - e, q[1].p, 4 * e);
  sa = s; ta = t; POINT(s, t, P); POINT(sa, ta, E);
  // A part that says nothing yet: facts that never come up stay without weight, so that they say nothing when they do.
  int silent = 1;
  for (int i = 0; i < h; i++) if (t.w2[i] != 0) silent = 0;
  if (silent) {
    unsigned char *known = enif_alloc(s.d);
    memset(known, 0, s.d);
    for (int i = 0; i < c.n; i++) for (int j = 0; j < c.at[i].n; j++) known[c.at[i].f[j].at] = 1;
    for (size_t i = 0; i < k.b.n; i++) for (size_t x = 0; x < k.b.at[i].n[0];) {
      const Head *o = (const Head *)(k.b.at[i].p[0] + x); const Fact *f = (const Fact *)(o + 1);
      for (int y = 0; y < o->n; y++) known[f[y].at] = 1;
      x += sizeof(Head) + (size_t)o->n * sizeof(Fact);
    }
    for (int i = 0; i < s.d; i++) if (!known[i]) memset(s.E + (size_t)i * e, 0, 4 * e);
    enif_free(known);
  }
  memcpy(E, P, 4 * N); memcpy(best, P, 4 * N); memset(m, 0, 4 * N); memset(v, 0, 4 * N);
  for (size_t i = 0; i < k.cases; i++) order[i] = (uint32_t)i;
  uint64_t rs = 88172645463325252ull + seed * 7919ull;
  for (int i = 0; i < 9; i++) rnd(&rs);
  double before = cases_judged(&sa, &ta, &c, &u, loss, by, &ru, S, z, d, ids), least = before, p1 = 1, p2 = 1;
  size_t pos = k.cases;
  int at = 0, waited = 0, slowed = 0, i_, ok = isfinite(before);
  for (i_ = 1; ok && i_ <= steps; i_++) {
    if (pos + C > k.cases) {
      for (size_t i = k.cases - 1; i > 0; i--) { size_t j = rnd(&rs) % (i + 1); uint32_t x = order[i]; order[i] = order[j]; order[j] = x; }
      pos = 0;
    }
    size_t n = 0; double all = 0;
    for (size_t i = 0; i < C; i++) { uint32_t x = order[pos + i]; all += k.weight[x]; for (size_t j = k.from[x]; j < k.from[x + 1]; j++) ids[n++] = (uint32_t)j; }
    said(&s, &c, S);
    said_of(&s, &t, &c, S, &k, ids, n, &r);
    memset(g, 0, 4 * N); memset(gS, 0, 4 * (size_t)c.n * e);
    float *gb1 = g + nW, *gw2 = gb1 + h, *gb2 = gw2 + h, *gE = gb2 + 1, *gb = gE + nE;
    for (size_t i = 0, x = 0; i < C; i++) {
      uint32_t at_ = order[pos + i]; int size = (int)k.sizes[at_];
      for (int j = 0; j < size; j++) z[j] = by * (k.base[ids[x + j]] + r.out[x + j]);
      if (size) case_loss(loss, size, z, k.target + k.from[at_], d);
      for (int j = 0; j < size; j++, x++) {
        float dz = (float)(all > 0 ? d[j] * by * k.weight[at_] / all : 0); const float *a = r.A + x * h; float *b = back + x * h;
        *gb2 += dz;
        for (int y = 0; y < h; y++) { gw2[y] += dz * a[y]; b[y] = a[y] > 0 ? dz * t.w2[y] : 0; gb1[y] += b[y]; }
      }
    }
    if (n) {
      mul_gta((int)n, h, Q, back, r.X, g);
#ifdef BLAS
      cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, (int)n, Q, h, 1, back, h, s.W, Q, 0, D, Q);
#else
      memset(D, 0, 4 * n * Q);
      for (size_t i = 0; i < n; i++) for (int j = 0; j < h; j++) { float x = back[i * h + j]; if (x != 0) for (int y = 0; y < Q; y++) D[i * Q + y] += x * s.W[(size_t)j * Q + y]; }
#endif
    }
    memset(DP, 0, 4 * r.pooled * Q);
    for (size_t i = 0; i < r.pooled; i++) r.slot[r.which[i]] = (uint32_t)i;
    for (size_t i = 0; i < n; i++) for (int j = 0; j < R; j++) {
      uint32_t b = k.refs[(size_t)ids[i] * R + j];
      if (b == NO_BLOB) continue;
      float *to = DP + (size_t)r.slot[b] * Q; const float *x = D + i * Q;
      for (int y = 0; y < Q; y++) to[y] += x[y];
    }
    for (size_t i = 0; i < r.pooled; i++) {
      r.slot[r.which[i]] = NO_BLOB;
      unpool(&s, &c, S, &k.b.at[r.which[i]], DP + i * Q, r.top + i * s.M * e, gE, gb, gS);
    }
    for (int i = 0; i < c.n; i++) {
      const float *x = gS + (size_t)i * e;
      for (int f = 0; f < c.at[i].n; f++) { float *to = gE + (size_t)c.at[i].f[f].at * e, y = c.at[i].f[f].v; for (int j = 0; j < e; j++) to[j] += y * x[j]; }
    }
    pos += C;
    p1 *= .9; p2 *= .999;
    float s1 = (float)(rate * sqrt(1 - p2) / (1 - p1)), keep = (float)fmin(0.998, (1. + i_) / (10 + i_)), in = 1 - keep, shrink = (float)(1 - rate * decay);
    for (size_t i = 0; i < N; i++) {
      float gi = g[i];
      m[i] = .9f * m[i] + .1f * gi; v[i] = .999f * v[i] + .001f * gi * gi;
      P[i] -= s1 * m[i] / (sqrtf(v[i]) + 1e-8f);
    }
    if (decay > 0) { for (size_t i = 0; i < nW; i++) P[i] *= shrink; for (int j = 0; j < h; j++) t.w2[j] *= shrink; for (size_t i = 0; i < nE; i++) s.E[i] *= shrink; }
    for (size_t i = 0; i < N; i++) E[i] = keep * E[i] + in * P[i];
    if (i_ % every == 0 || i_ == steps) {
      double x = cases_judged(&sa, &ta, &c, &u, loss, by, &ru, S, z, d, ids);
      if (!isfinite(x)) { ok = at > 0; break; }
      if (x < least - 1e-6) { least = x; at = i_; waited = 0; memcpy(best, E, 4 * N); }
      else if (++waited >= patience) {
        if (slowed >= slower) { i_++; break; }
        slowed++; rate *= .2; waited = 0;
        memcpy(P, best, 4 * N); memcpy(E, best, 4 * N);
      }
    }
  }
  for (size_t i = 0; ok && i < N; i++) ok = isfinite(best[i]);
  ERL_NIF_TERM result = ok ? enif_make_tuple5(env,
      enif_make_tuple6(env, binary(env, best + nW + 2 * (size_t)h + 1, nE), binary(env, best + N - e, e), binary(env, best, nW),
                       binary(env, best + nW, h), binary(env, best + nW + h, h), binary(env, best + nW + 2 * (size_t)h, 1)),
      enif_make_double(env, before), enif_make_double(env, least), enif_make_int(env, at), enif_make_int(env, i_ - 1))
    : enif_make_atom(env, "diverged");
  enif_free(P); enif_free(E); enif_free(best); enif_free(g); enif_free(m); enif_free(v); enif_free(S); enif_free(gS); enif_free(back);
  enif_free(D); enif_free(DP); enif_free(z); enif_free(d); enif_free(ids); enif_free(order); no_room(&r); no_room(&ru);
  forget_cases(&k); forget_cases(&u); forget(&c);
  return result;
}

TERM native(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) { return enif_make_atom(env, "true"); }

static int upgrade(ErlNifEnv *env, void **priv, void **old, ERL_NIF_TERM info) { return 0; }

static ErlNifFunc functions[] = {
  {"native?", 0, native}, {"run", 6, run}, {"run_many", 6, run, ERL_NIF_DIRTY_JOB_CPU_BOUND},
  {"moments", 3, moments, ERL_NIF_DIRTY_JOB_CPU_BOUND}, {"score", 5, score, ERL_NIF_DIRTY_JOB_CPU_BOUND},
  {"fit", 10, fit, ERL_NIF_DIRTY_JOB_CPU_BOUND}, {"set_says", 6, set_says}, {"set_score", 7, set_score, ERL_NIF_DIRTY_JOB_CPU_BOUND},
  {"cards_says", 6, cards_says, ERL_NIF_DIRTY_JOB_CPU_BOUND}, {"cards_fit", 8, cards_fit, ERL_NIF_DIRTY_JOB_CPU_BOUND},
  {"set_fit", 10, set_fit, ERL_NIF_DIRTY_JOB_CPU_BOUND}, {"set_cards", 1, set_cards, ERL_NIF_DIRTY_JOB_CPU_BOUND}, {"half", 2, half}, {"half_many", 2, half, ERL_NIF_DIRTY_JOB_CPU_BOUND}};

ERL_NIF_INIT(Elixir.Doppelgang.Native, functions, NULL, NULL, upgrade, NULL)
