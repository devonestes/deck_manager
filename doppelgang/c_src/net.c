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

TERM native(ErlNifEnv *env, int argc, const ERL_NIF_TERM argv[]) { return enif_make_atom(env, "true"); }

static int upgrade(ErlNifEnv *env, void **priv, void **old, ERL_NIF_TERM info) { return 0; }

static ErlNifFunc functions[] = {
  {"native?", 0, native}, {"run", 6, run}, {"run_many", 6, run, ERL_NIF_DIRTY_JOB_CPU_BOUND},
  {"moments", 3, moments, ERL_NIF_DIRTY_JOB_CPU_BOUND}, {"score", 5, score, ERL_NIF_DIRTY_JOB_CPU_BOUND},
  {"fit", 10, fit, ERL_NIF_DIRTY_JOB_CPU_BOUND}, {"half", 2, half}, {"half_many", 2, half, ERL_NIF_DIRTY_JOB_CPU_BOUND}};

ERL_NIF_INIT(Elixir.Doppelgang.Native, functions, NULL, NULL, upgrade, NULL)
