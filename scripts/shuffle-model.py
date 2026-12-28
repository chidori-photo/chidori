#!/usr/bin/env python3
"""A second version of the shuffles in decision 0019, to check the one in Swift.

Usage: scripts/shuffle-model.py            prints the golden orders
       scripts/shuffle-model.py --check    compares them with those in the Swift tests
       scripts/shuffle-model.py --limit    shows what a limit on runs costs

The golden orders in Tests/ChidoriDomainTests/Shuffle come from here and not from the code that
they test. A seed promises its order, so if one of them has to change, that is a new algorithm
version (`ShuffleConfiguration.algorithmVersion`): change this model and the code separately.

It follows the decision as literally as possible and doesn't try to be fast. Where the Swift code
keeps running sums or lists of what is left, this counts again at every step. Only the order in
which random numbers are drawn has to be the same.
"""

import pathlib
import re
import sys

MASK = 2**64 - 1

# MARK: Random numbers


class Random:
    """SplitMix64."""

    def __init__(self, seed):
        self.state = seed

    def next(self):
        self.state = (self.state + 0x9E3779B97F4A7C15) & MASK
        z = self.state
        z = ((z ^ (z >> 30)) * 0xBF58476D1CE4E5B9) & MASK
        z = ((z ^ (z >> 27)) * 0x94D049BB133111EB) & MASK
        return z ^ (z >> 31)

    def below(self, bound):
        """Lemire's method: the upper half of a product, without the few that would favor some."""
        while True:
            product = self.next() * bound
            if product & MASK >= 2**64 % bound:
                return product >> 64

    def fraction(self):
        return (self.next() >> 11) / 2**53

    def shuffled(self, items):
        """Fisher-Yates, from the last place to the second."""
        items = list(items)
        for place in range(len(items) - 1, 0, -1):
            other = self.below(place + 1)
            items[place], items[other] = items[other], items[place]
        return items


# The numbers of `ShuffleSeed.Purpose`.
ARRIVALS, MISSING, FOLDER, COLLECTION = 1, 3, 4, 5


def random_for(seed, purpose, ids=(0,)):
    scrambled = Random(seed).next()
    for value in (purpose, *ids):
        scrambled = Random(scrambled ^ value).next()
    return Random(scrambled)


def derived(seed, purpose, source_id):
    """The seed of a folder or a smart collection, made from the app's."""
    return random_for(seed, purpose, [source_id]).next()


# MARK: Strategies. Each returns the group of every place in the order.


def stratified(sizes, random):
    left, order, taking_part = dict(sizes), [], sorted(sizes)
    while taking_part:
        taking_part = random.shuffled(taking_part)
        for group in taking_part:
            order.append(group)
            left[group] -= 1
        taking_part = [group for group in taking_part if left[group] > 0]
    return order


def weighted(sizes, random, strength):
    left, order = dict(sizes), []
    for _ in range(sum(sizes.values())):
        weights = [(group, round(left[group] ** (1 - strength) * 2**20)) for group in sorted(left) if left[group] > 0]
        position = random.below(sum(weight for _, weight in weights))
        for group, weight in weights:
            if position < weight:
                break
            position -= weight
        order.append(group)
        left[group] -= 1
    return order


def distributed(sizes, random):
    marks = [((part + random.fraction()) / sizes[group], group) for group in sorted(sizes) for part in range(sizes[group])]
    return [group for _, group in sorted(marks)]


def hierarchical(sizes, random, parents):
    """A branch is ("own", folder) for the photos of a folder, or ("in", folder) for a subfolder."""
    left = dict(sizes)
    rounds = {}

    def total(folder):
        return left.get(folder, 0) + sum(total(child) for child in parents if parents[child] == folder)

    def branches(folder):
        found = [("own", folder)] if left.get(folder, 0) > 0 else []
        return found + [("in", child) for child in sorted(parents) if parents[child] == folder and total(child) > 0]

    def next_group(folder):
        # Who takes part and in which order is decided when the round begins. The next one begins with
        # those left in the order in which they had their turn.
        now, after = rounds.get(folder) or ([], None)
        if not now:
            now, after = random.shuffled(branches(folder) if after is None else after), []
        branch, now = now[0], now[1:]
        kind, inside = branch
        # A folder with a single branch has nothing to balance, so no round begins there.
        while kind == "in" and inside not in rounds and len(branches(inside)) == 1:
            kind, inside = branches(inside)[0]
        rounds[folder] = (now, after)
        group = inside if kind == "own" else next_group(inside)
        if kind == "own":
            left[group] -= 1
        if total(branch[1]) > 0 if branch[0] == "in" else left[branch[1]] > 0:
            after.append(branch)
        return group

    root = next(folder for folder in parents if parents[folder] is None)
    return [next_group(root) for _ in range(sum(sizes.values()))]


def limited(order, sizes, limit):
    """The limit on runs, section 4 of the decision."""
    left, waiting, result, run = dict(sizes), list(order), [], 0
    # Counted once and then kept up to date, or `--limit` would take minutes.
    count = len(order)
    while count > 0:
        largest = max(sorted(left), key=lambda group: left[group])
        others = count - left[largest]
        can_be_held = left[largest] <= limit * (others + 1)
        longest = limit if can_be_held else -(-left[largest] // (others + 1))
        blocked = result[-1] if result and run >= longest else None
        if others == 0 or can_be_held and left[largest] > limit * others and largest != blocked:
            group = largest
        else:
            group = next(group for group in waiting if group != blocked)
        waiting.remove(group)
        run = run + 1 if result and result[-1] == group else 1
        result.append(group)
        left[group] -= 1
        count -= 1
    return result


# MARK: Orders of photos


def order(folders, missing, seed, strategy=None, limit=None):
    """The photos of `folders` (a list of IDs for each folder), then the missing ones.

    Without a strategy, all photos are alike.
    """
    random = Random(seed)
    if strategy is None:
        result = random.shuffled(sorted(id for ids in folders.values() for id in ids))
    else:
        # First the photos within each group, then which group is next.
        photos = {group: random.shuffled(sorted(folders[group])) for group in sorted(folders)}
        sizes = {group: len(ids) for group, ids in photos.items()}
        groups = strategy(sizes, random)
        if limit:
            groups = limited(groups, sizes, limit)
        result = [photos[group].pop(0) for group in groups]
    return result + random_for(seed, MISSING).shuffled(sorted(missing))


def arrivals(ids, seed):
    ids = sorted(ids)
    return random_for(seed, ARRIVALS, ids).shuffled(ids)


# MARK: Golden orders

SEED = 2026


def golden():
    """For each Swift test file, its orders: a name, what stands before the order there, its photos.

    What stands before it says which test or case it belongs to. It is there only once, and without
    spaces and the "_" in numbers. After "…", something else may come first.
    """
    def numbers(bound):
        random = Random(42)
        return [random.below(bound) for _ in range(6)]

    bounds = [(str(bound), bound) for bound in (1, 2, 6, 1_000)] + [("(1<<63)+1", 2**63 + 1), ("UInt64.max", 2**64 - 1)]
    yield "UnbiasedRandomTests.swift", [
        *((f"below {text}", f"({text},", numbers(bound)) for text, bound in bounds),
        ("ten numbers", "shuffle(&numbers,in:0..<10,cancellation:&cancellation)#expect(numbers==",
         Random(42).shuffled(range(10))),
    ]

    folders = {1: [1, 2], 2: [3, 4, 5], 3: list(range(6, 13)), 4: [13, 14]}
    parents = {1: None, 2: 1, 3: 2, 4: 1}
    missing = range(20, 25)

    def in_tree(sizes, random):
        return hierarchical(sizes, random, parents)

    def by_strength(strength):
        return lambda sizes, random: weighted(sizes, random, strength)

    strategies = [
        ("uniform", "(.uniform,", None, None),
        ("stratified", "(.stratified(by:.folder),", stratified, None),
        *((f"weighted {strength}", f"(.weighted(by:.folder,strength:trystrength({strength})),", by_strength(strength), None)
          for strength in (0, 0.5, 1)),
        ("distributed", "(.distributed(by:.folder),", distributed, None),
        ("hierarchical", "(.hierarchical(),", in_tree, None),
        ("weighted 0, limit 1", "(.weighted(by:.folder,strength:trystrength(0),runLimit:one),", by_strength(0), 1),
        ("distributed, limit 1", "(.distributed(by:.folder,runLimit:one),", distributed, 1),
        ("hierarchical, limit 1", "(.hierarchical(runLimit:one),", in_tree, 1),
    ]
    orders = [(name, before, order(folders, missing, SEED, strategy, limit)) for name, before, strategy, limit in strategies]
    yield "ShuffleTests.swift", [
        *((name, before, ids[:14]) for name, before, ids in orders),
        ("missing", "#expect(order==expected+", orders[0][2][14:]),
    ]

    sessions = []
    for name, population, purpose, source_id in [
        ("folder 1", "Population(folderID:1)", FOLDER, 1), ("folder 2", "Population(folderID:2)", FOLDER, 2),
        ("smart collection 2", ".collection(2)", COLLECTION, 2),
    ]:
        seed = derived(SEED, purpose, source_id)
        case = f"GoldenOrder(population:{population},"
        sessions.append((name, f"{case}order:", order({0: range(1, 15)}, missing, seed)))
        sessions.append((f"{name}, arrivals", f"{case}…arrivals:", arrivals(range(30, 35), seed)))
    yield "OrderingSessionTests.swift", sessions

    yield "ShuffleUpdateTests.swift", [
        ("one gone", "updated([5,3,9,1,7],removing:[9],adding:[10,11,12,14])==",
         [5, 3, 1, 7] + arrivals([10, 11, 12, 14], SEED)),
        ("two gone, one came back", "updated([5,3,9,1,7],removing:[9,3],adding:[12,3,11,1,10,12,14])==",
         [5, 1, 7] + arrivals([3, 10, 11, 12, 14], SEED)),
    ]


def order_after(before, text):
    """The whole array that stands after `before` in a Swift file, or None."""
    case, _, label = before.partition("…")
    if text.count(case) != 1:
        return None
    rest = text.split(case)[1].partition(label)[2] if label else text.split(case)[1]
    array = re.match(r"\[([\d,]*)\]", rest)
    return array and [int(number) for number in array[1].split(",") if number]


def check():
    tests = pathlib.Path(__file__).resolve().parent.parent / "Tests/ChidoriDomainTests/Shuffle"
    problems = count = 0
    for file, orders in golden():
        # Without comments, where an order wouldn't be tested.
        text = re.sub(r"//.*|[\s_]", "", (tests / file).read_text())
        for name, before, ids in orders:
            count += 1
            found = order_after(before, text)
            if found != ids:
                problems += 1
                print(f"{file}, {name}: the model has {ids}, the test {found or 'no order that this script finds'}",
                      file=sys.stderr)
    if problems:
        sys.exit(1)
    print(f"All {count} golden orders are in the Swift tests.")


def show_limit():
    """Two groups that are balanced well, until a limit makes the small one wait."""
    sizes, first = {1: 9_000, 2: 1_000}, 2_000
    print(f"Photos of the small group among the first {first:,}, with groups of 9,000 and 1,000:")
    for name, strategy in [("stratified", stratified), ("weighted 1", lambda sizes, random: weighted(sizes, random, 1)),
                           ("distributed", distributed)]:
        groups = strategy(sizes, Random(SEED))
        counts = {limit: limited(groups, sizes, limit)[:first].count(2) for limit in (2, 8, 9, 10, 20, 100)}
        print(f"  {name}: {groups[:first].count(2)} without a limit, "
              + ", ".join(f"{count} with {limit}" for limit, count in counts.items()))


if __name__ == "__main__":
    if sys.argv[1:] == ["--check"]:
        check()
    elif sys.argv[1:] == ["--limit"]:
        show_limit()
    elif len(sys.argv) == 1:
        for file, orders in golden():
            print(file)
            for name, _, ids in orders:
                print(f"  {name}: {ids}")
    else:
        sys.exit("usage: scripts/shuffle-model.py [--check | --limit]")
