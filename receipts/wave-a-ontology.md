# Wave A ontology receipt

Standing: UNVERIFIED

## Files edited
- /Users/sac/ash_pplan/ontology/ontology.ttl: ViableSystemShape gains vsm:systemLevel (integer,
  1..5, min/max 1) and vsm:parentSystem (max 1); new vsm:VsmParentLevelShape with two
  SPARQLConstraints (every parent has a child at each level 1-5; no duplicate level);
  declared vsm:systemLevel, vsm:parentSystem. Existing prefixes and shapes kept.
- vsm-pack namespace is now https://chatmangpt.com/ontologies/vsm# (the vsm: of ontology.ttl) in:
  templates/vsm_resources.ex.tera, templates/vsm_homeostatic_cycle.ex.tera,
  gates/no-orphan-spec.rq, shapes/vsm.shacl.ttl, queries/resources.rq, ontology.ttl
  (owl:imports). vsm_reactor and vsm_resource templates already used it.

## Dead files not deleted (no shell, no delete tool)
- ggen-staging/vsm-pack/queries/extract_vsm_resources.rq
- ggen-staging/vsm-pack/queries/extract_vsm_attributes.rq
No template, pack.toml or ggen.toml.fragment cites them (grep for extract_vsm hit only the files
themselves). Coordinator: `rm` both.

## Notes
- vsm:ResourceSpec/module/table/ord data the templates query is not in ontology.ttl (it uses
  vsm:Resource/ashModule); templates vsm_resources and homeostatic_cycle may now return no rows
  until ResourceSpec triples exist in the chatmangpt namespace. Not verified.
- No validation was run (no shell). Coordinator: ggen graph validate / sync run.
