# queue_rabbitmq

The jobs of BinX's [queue](https://github.com/binx-packages/queue) package, kept in [RabbitMQ](https://www.rabbitmq.com), written in BinX.

```sh
binx add github.com/binx-packages/queue
binx add github.com/binx-packages/queue-rabbitmq
```

```
import queue
import queue_rabbitmq

fn send_receipt(j: queue.Job) -> ! {
  print("receipt for order {j.payload}")
}

fn main() -> ! {
  let s = queue_rabbitmq.on_rabbitmq("amqp://shop:secret@127.0.0.1:5672/")?

  queue.push(s, queue.job("send_receipt", "1043").on_queue("emails"))?

  queue.worker(s)
    .handle("send_receipt", send_receipt)
    .serve("emails", 4)
    .run()
}
```

RabbitMQ is the most used open-source message broker: messages on disk, replicated across a cluster, each given to one receiver and taken back if that receiver goes away. Your job code is the same as on any other store; changing from PostgreSQL to RabbitMQ is changing the line that makes the store.

## Contents

- [Making the store](#making-the-store)
- [What works, and what RabbitMQ can't do](#what-works-and-what-rabbitmq-cant-do)
- [How it keeps jobs](#how-it-keeps-jobs)
- [Compared with Laravel's and Go's RabbitMQ queues](#compared-with-laravels-and-gos-rabbitmq-queues)
- [Tests](#tests)
- [License](#license)

## Making the store

| | |
|---|---|
| `queue_rabbitmq.on_rabbitmq(url)?` | The store on the server at `url` (as the [rabbitmq](https://github.com/binx-packages/rabbitmq) package reads it: `amqp://user:password@host:port/vhost`, `amqps://` for TLS, `?connection_name=` to find it in the management UI). The connection opens at once, so a server that's down fails here. `store.close()` closes it. |
| `queue_rabbitmq.on_rabbitmq_with(url, prefix)?` | The same, with a prefix in front of every queue's name: several apps on one virtual host, or tests. |

Queue names can be anything up to 255 bytes with the suffixes below; a longer one fails when the job is pushed, with Invalid.

Workers in the program that pushed a job are woken at once; workers in other programs see it on their timer (`poll_every`, every second by default).

If the server closes the channel (it refuses something, or the connection drops), the call fails with why, the jobs this program's workers held go back to their queues (their try counted), and the next call opens a new channel.

## What works, and what RabbitMQ can't do

RabbitMQ keeps messages, not a table of jobs: it can't look one up by the queue's id, or list them. So this store passes [`queue.check_broker`](https://github.com/binx-packages/queue#stores-on-a-message-broker), the checks for stores on a message broker, rather than `check_store`.

**Works as on any store:** pushing (one job or many, each confirmed by RabbitMQ before `push` returns), delays and `at` times of any length, time limits (a job held past its limit is given back to another worker), retries with backoff (the attempt count, errors and meta carried along), jobs that fail for good, `touch` (a worker that needs more time), `queue.counts`, `queue.clear`, and everything built on these: chains, workflows, schedules and the dashboard's counts.

**Kept roughly:** priorities. Quorum queues have two: priority 0 (the default) goes before the rest.

**Counts cover the queues this program has used** (pushed to, served or cleared): AMQP can't list a server's queues. Jobs held by other programs show as ready to them, not running.

**Needs a coordinator** (`store.with_coord(...)`, borrowing a Redis or PostgreSQL store's `coord`): unique jobs, rate limits, batches and running on one server only.

**Answers Unavailable:** `queue.find`, `queue.list`, and retrying, cancelling or deleting one job by id (`queue.retry`, `queue.cancel`, `queue.delete`). Dead jobs wait in the queue `<queue>.dead`, where `queue.counts` counts them, `queue.clear(s, name, "dead")` empties it, and the management UI or a shovel can move them back.

## How it keeps jobs

| The queue | In RabbitMQ |
|---|---|
| A queue | The quorum queue `<prefix><queue>`: durable and replicated, with no delivery limit (the store counts tries itself) |
| A job | A persistent message whose body is JSON: the job's kind, payload, options and meta, its own id, and the attempts before this message |
| Delay, or a time to run at | Wait queues of fixed lengths, `<queue>.wait.<seconds>` (1, 2, 5, 10, 30 seconds, 1, 5 and 15 minutes, 1 and 6 hours, a day), each handing its messages back to the queue when their time is up. A delay waits in the longest that fits, then again for the rest: since every message in a wait queue waits as long, a short delay never waits behind a long one. No plugin needed |
| Taking a job | `basic.get`, acknowledged when the job finishes; the attempt is the body's count plus one, plus RabbitMQ's `x-delivery-count` (the times the message came back because a program holding it stopped) |
| Done | The message is acknowledged |
| Tried again later | Published again with the new count, errors and delay; then the old one is acknowledged |
| Failed for good | Published to `<queue>.dead` with its last error |
| A worker stuck past its time limit | `rescue` (run by workers) publishes the job again, its try counted, and acknowledges the old message |
| A program that stops with jobs in hand | RabbitMQ gives them back when its connection closes; past their tries, they go to the dead queue, and what waits for them (a sequence, a batch) goes on |
| A body that isn't a job | Moved to the dead queue as it is |

Finished jobs aren't kept (`prune` has nothing to do).

RabbitMQ gives each message at least once. A job whose worker passes its time limit can run twice: as on every queue, a job should be safe to run again (or be unique through a coordinator).

## Compared with Laravel's and Go's RabbitMQ queues

| | Laravel (vladimir-yuldashev/laravel-queue-rabbitmq) | Go (Watermill, machinery) | queue_rabbitmq |
|---|---|---|---|
| Delays | Per-delay queues with a TTL, or the delayed-message plugin | Not built in: the delayed-message plugin, or your own | Wait queues of fixed lengths, no plugin, any length |
| Retries | `tries`, `backoff` | Middleware, your code | `tries`, backoff, attempt count and errors kept across retries |
| Failed jobs | The `failed_jobs` table in your database | A poison queue | The queue `<queue>.dead`, with the last error |
| A stuck worker | Waits for RabbitMQ's consumer timeout (30 minutes) | The same | Given back after the job's own time limit |
| Quorum queues | Optional | Optional | Always |
| Unique jobs, rate limits, batches | Need the cache and the database | Your code | Need a coordinator (`store.with_coord(...)`) |

## Tests

```sh
./test.sh          # starts RabbitMQ 4.4 in Docker, runs the tests with 100% coverage
./test.sh --all    # 4.3 and 4.4
```

The tests run `queue.check_broker` against a real server, two stores sharing a queue (every job runs once), touching and rescuing, a program that stops with a job in hand, delays in two rounds, odd messages, refusals, and a connection closed by the server (through the management API).

## License

[Apache License 2.0](LICENSE).
