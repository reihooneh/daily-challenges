/* Random but plausible hospitals, for validation, benchmarks and tests.
 *
 * Pipes are sized the way real ones are: for the diversified design flow of the
 * wards they serve (10 L/min for the first bed and 1.5 for each other, as in HTM
 * 02-01; further wards are assumed to count half), taking the smallest standard copper tube that
 * keeps the loss per metre small. The pandemic then asks for ten times that. */
#include "oxreach.h"

#include <stdio.h>
#include <string.h>

static int add_node(Model *m, double z)
{
    Node *n = &m->nodes[m->n_nodes];
    snprintf(n->id, sizeof n->id, "n%d", m->n_nodes);
    n->z = z;
    return m->n_nodes++;
}

/* Smallest bore (12 to 54 mm tube) losing under 0.03 kPa a metre near 400 kPa. */
static double size_bore(double design_flow)
{
    static const double bores[] = {10.0, 13.6, 20.2, 26.2, 32.6, 39.6};
    const double budget = 0.03 * 2.0 * 510.0; /* kPa^2 per metre */
    for (size_t i = 0; i < sizeof bores / sizeof bores[0]; i++) {
        PipeLaw l = pipe_law(&gas_oxygen, bores[i], 1.0, 1.5, 0, 0);
        if (pipe_drop(&l, design_flow, NULL) < budget)
            return bores[i];
    }
    return 51.6;
}

static void add_pipe(Model *m, int a, int b, double bore, double length)
{
    Pipe *p = &m->pipes[m->n_pipes];
    *p = (Pipe){.a = a, .b = b, .bore = bore, .length = length, .fittings = 0.25 * length,
                .rough = 1.5, .open = true};
    snprintf(p->id, sizeof p->id, "p%d", m->n_pipes++);
}

/* A main up a riser, a corridor per floor, wards strung along it, and now and then
 * a ward added later on the end of its neighbour's pipe. */
void synth_hospital(Rng *r, int wards, bool loops, Model *m)
{
    const double ward_flow = 10.0 + 23 * 1.5;
    memset(m, 0, sizeof *m);
    snprintf(m->name, sizeof m->name, "Synthetic hospital");
    m->line_min = 370.0;
    m->o2_limit = 0.235;
    const double flows[TH_COUNT] = {2, 10, 15, 75, 60};
    memcpy(m->therapy_flow, flows, sizeof flows);
    m->sd_common = 0.15;
    m->sd_ward = 0.25;
    m->sd_pipe = 0.25;
    m->sd_set = 3.0;

    int plant = add_node(m, 0.0);
    int trunk = plant;
    int at = plant;
    int last = -1;
    for (int w = 0; w < wards; w++) {
        int on_floor = w % 4;
        if (on_floor == 0) {
            int fed = wards - w;
            int up = add_node(m, w);
            add_pipe(m, trunk, up, size_bore(ward_flow * (1 + 0.5 * (fed - 1))),
                     w ? 6.0 : 30.0 + 70.0 * rng_uniform(r));
            trunk = at = up;
        }
        int fed = wards - w < 4 - on_floor ? wards - w : 4 - on_floor;
        int corridor = add_node(m, m->nodes[trunk].z);
        add_pipe(m, at, corridor, size_bore(ward_flow * (1 + 0.5 * (fed - 1))),
                 10.0 + 25.0 * rng_uniform(r));
        at = corridor;
        int from = on_floor > 0 && rng_uniform(r) < 0.2 ? last : corridor;
        int node = add_node(m, m->nodes[trunk].z);
        Ward *wd = &m->wards[m->n_wards++];
        snprintf(wd->id, sizeof wd->id, "w%d", w);
        snprintf(wd->label, sizeof wd->label, "Ward %d", w + 1);
        wd->node = node;
        wd->beds = 12 + rng_below(r, 17);
        wd->accepts = wd->beds;
        wd->mixing = 0.7;
        wd->patients[TH_NASAL] = rng_below(r, 7);
        wd->patients[TH_MASK] = rng_below(r, 3);
        wd->patients[TH_HFNO] = rng_uniform(r) < 0.3 ? 1 : 0;
        double design = 10.0 + (wd->beds - 1) * 1.5;
        add_pipe(m, from, node, size_bore(design), 8.0 + 30.0 * rng_uniform(r));
        last = node;
        if (loops && w > 0 && rng_uniform(r) < 0.4)
            add_pipe(m, node, m->wards[rng_below(r, w)].node, size_bore(design),
                     20.0 + 40.0 * rng_uniform(r));
    }
    Source *s = &m->sources[m->n_sources++];
    snprintf(s->id, sizeof s->id, "vie");
    s->node = plant;
    s->set_kpa = 415.0;
    s->capacity = s->sustained = wards < 10 ? 1500.0 : wards < 20 ? 3000.0 : 6000.0;
    s->droop = 8.0;
    s->level = 1.0;
}
