# ash_pplan root justfile — minimal. Per-lane modules live under justfile.d/
# (fleet Justfile law: NN-<topic>.just, unique variable prefixes per module,
# one import line per module).

import 'justfile.d/10-fm-burnin.just'

# default: list available recipes
default:
    @just --list
