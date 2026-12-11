fn route_revalidation_matches(target: &str, route: &str) -> bool {
    // A route target addresses all bindings at that path, not a query key.
    target.starts_with('/')
        && !target.starts_with("//")
        && route.split(['?', '#']).next() == Some(target)
}
