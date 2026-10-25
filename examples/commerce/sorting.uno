// Upstream `lib/constants.ts` `sorting`: the search sort options, in display
// order. Shared by the server (ordering, sort list) and the browser (the
// /search loading shell renders the same list).
import "uno:list" as list
import { Keep, Drop } from "uno:core"

export type SortKey = | Relevance | BestSelling | CreatedAt | Price

/// One sort option. Relevance has no slug (it is the absence of `sort`).
export type Sorting = Sorting(title: String, slug: Option<String>, key: SortKey, reverse: Bool)

export let relevance: Sorting = Sorting(title: "Relevance", slug: None, key: Relevance, reverse: false)

export let sortings: List<Sorting> = [
  relevance,
  Sorting(title: "Trending", slug: Some("trending-desc"), key: BestSelling, reverse: false),
  Sorting(title: "Latest arrivals", slug: Some("latest-desc"), key: CreatedAt, reverse: true),
  Sorting(title: "Price: Low to high", slug: Some("price-asc"), key: Price, reverse: false),
  Sorting(title: "Price: High to low", slug: Some("price-desc"), key: Price, reverse: true),
]

/// `sorting.find((item) => item.slug === sort) || defaultSort`. A `sort`
/// that is absent, repeated (an array upstream) or unknown means Relevance.
export function fromSlug(slug: Option<String>): Sorting {
  return match slug {
    None => relevance,
    Some(value) => match list.head(of: list.filter(over: sortings, where: (item: Sorting) => item.slug == Some(value) ? Keep : Drop)) {
      None => relevance,
      Some(found) => found,
    },
  }
}
