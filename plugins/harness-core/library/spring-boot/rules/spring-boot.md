---
paths:
  - "**/*.java"
  - "**/application*.{yml,yaml,properties}"
---
# Spring Boot の規約

Spring Boot のアプリケーションの規範。共通の規範（`rules/coding/coding.md` ほか）と `rules/java.md` に足すもの。

## 共通の規範の読み替え

- `rules/naming/naming.md`「ファイル名」の「使ったライブラリ・API の名前をモジュール名にしない」: interface の実装クラスには当てず、
  `Impl` ではなく実装の違いを名前に出す（`JpaOrderRepository`・`StripePaymentGateway`）。interface のほうは、共通の規範のとおり何を持っているかで名付ける。
  実装が 1 つで違いを名付けられないなら、`Default` を付けるか interface を作らない
- `rules/coding/coding.md`「関数のシグネチャ」の引数の上限（3 つ）: Bean のコンストラクタと `@Bean` メソッドが受け取る依存、
  `@ConfigurationProperties` の record の項目には当てず、数を減らすためだけにまとめる型を作らない。
  Bean の依存が多くなったときは下の「依存の注入と Bean の定義」のとおりクラスを分ける

## ドメイン型

- ドメイン型の生成時の検証は、record のコンパクトコンストラクタか、private コンストラクタと static のファクトリメソッドに置く
- record で失敗を例外ではなく値で返すなら、static のファクトリメソッドを入口にし、正準コンストラクタ（record より狭い可視性にできず隠せない）の検証も残す。
  生成の経路を 1 つに絞るなら、private コンストラクタを持つ final クラスにする
- 状態遷移や計算は、ドメイン型のメソッドか同じドメインのモジュールの関数に置き、アプリケーションサービスに置かない
- 状態によって許される操作が変わるなら、フラグとチェックのメソッドより、状態ごとに型を分けることを検討する
- `@Service` は外部とのやり取りと段取り（読み込み・ドメインへの委譲・保存・イベントの配信）に留める。
  データだけのエンティティと太い `@Service` は、ロジックが薄い部分（コード生成で始めた CRUD など）でだけ使い、ルールが増えた箇所からドメインへ移す

## Bean にするもの

- ドメイン型（値の型・エンティティ・集約）は Bean にしない。値の型は使う場所で `new` かファクトリメソッドで作り、
  エンティティはリポジトリかファクトリが作る。プールして使い回さない
- 判断に外部の値（重複の有無・設定値・時刻）が要るときは、まず Bean の側でその値を読み、型のファクトリメソッドへ引数で渡す形にする
- ドメインサービスやファクトリを Bean にするなら状態を持たせず、フィールドはコンストラクタで受け取る `final` の協調者だけにする
- Bean のフィールドにリクエストごとの値（利用者・作業途中のデータ）を置かず、引数と戻り値で流す
- `ThreadLocal` を自前で使うのは避け、使うなら `finally` で `remove` する
- Bean がキャッシュを持つなら、上限と期限を最初から付ける。`@Cacheable` も Spring Boot の既定（simple）は上限も期限も無いので、
  Caffeine などに替えて上限と期限を設定する
- `EntityManager` を直接使う自作のリポジトリの実装には、`@Component` ではなく `@Repository` を付ける（JPA の例外が `DataAccessException` に変換される）

## interface とパッケージの境界

- `@Service` はまずクラスのまま書く。実装が 1 つしかない interface と `Impl` の組を習慣で作らない
- interface を切るのは、実装が実際に複数ある（環境・設定で切り替えるものを含む）・モジュールの外へ公開する API で実装を隠したい・
  外部（決済・メールなど）に求めることを使う側で定める・使う側に狭い役割だけを見せたい、のどれかのときだけにする
- 機能のパッケージの外から使わない型は、パッケージプライベートにする。サブパッケージに分けてまたいで使う型を `public` にしたら言語では境界を守れないので、
  Spring Modulith の `ApplicationModules` の `verify()` か ArchUnit のテストで固定する

## 依存の注入と Bean の定義

- Bean にするクラスはコンストラクタ注入にする
- 依存が多くてコンストラクタを書くのがつらくなったら、フィールド注入に変えずにクラスを分ける。フィールド注入を使ってよいのはテストクラスだけにする
- ドメインの型から Spring の Bean を呼ばない（`ApplicationContext` から取り出さない・`@Value` で設定値を読まない）。設定値は Bean の側で読んで渡す
- ドメインが Spring の Bean やアプリケーション層に依存しないことは、ArchUnit・jMolecules・Spring Modulith などのテストで固定する
- ドメインのクラスに Spring のアノテーションも置かないなら、`@Configuration` の `@Bean` メソッドで登録する
- `@Configuration` は機能ごとに小さく分け、その機能のパッケージに置く。`@EnableJpaAuditing` のような特定の領域の設定・`@EntityScan`・追加の `@ComponentScan` を
  メインクラスに書かない（スライスのテストにも読まれ、関係の無いテストが壊れることがある）
- `@Configuration(proxyBeanMethods = false)` にし、他の Bean は `@Bean` メソッドの引数で受け取る。`@Bean` メソッドどうしを呼び合わない

## 設定

- 自作の設定のキーが複数あるなら `@ConfigurationProperties` の record にまとめる。`@Value` は単発の値か SpEL が要るときに限り、キーは kebab-case で書く
- 設定の record には `@Validated` と制約（`@NotNull` など）を付け、ネストした型も検証するなら `@Valid` を付ける。
  ネストした型は下のキーが 1 つも無いと `null` になるので、常に要るなら空の `@DefaultValue` を付ける
- `application.yml` には全環境に共通の値と安全な既定値を書き、プロファイルは環境によって構成が変わる部分にだけ使う（機能フラグやモックの切り替えに使わない）。
  接続先など環境ごとに違う値は、プロファイルを増やさず環境変数などで外から渡す
- `application.yml` に `spring.profiles.active` を書かない（本番で上書きし忘れると、開発の設定で動く）。`SPRING_PROFILES_ACTIVE` などで外から渡す
- 秘密情報は、マウントしたファイルを `spring.config.import` の `configtree:` で読むか、Vault などから渡す
- 設定ファイルは `.yml` か `.properties` のどちらかに揃える（同じ場所に両方あると `.properties` が勝つ）

## トランザクションの境界

- `@Transactional` は、サービス層の具象クラスの、外から呼ばれるメソッドに付ける。コントローラー・ドメイン型・interface には付けない
- 読み取りだけのユースケースは `readOnly = true` にする。クラスの既定は `readOnly = true` にせず、読み書きにして読み取りだけ上書きするか、
  メソッドごとに付ける（JPA では、付け忘れた書き込みがエラーなしに保存されない）
- `readOnly`・`isolation`・`timeout` は境界のメソッドにだけ書く。既存のトランザクションに参加する内側のメソッドでは、既定では黙って無視される
- 同じクラスの中から `@Transactional` のメソッドを呼んで、その設定に頼らない（既定のプロキシ方式では黙って効かない）。別の Bean に分けるか `TransactionTemplate` で書く
- `private`・`final` のメソッド、`@PostConstruct` の中、`new` したオブジェクトでは `@Transactional` に頼らない（トランザクションが始まらないまま、呼び出しは通る。
  `final` は起動時のログに警告が出ることがあるだけで、注入したフィールドが null に見えて落ちることもある）。
  別スレッドに渡した処理にもトランザクションは引き継がれない
- JPA の Web アプリでは `spring.jpa.open-in-view=false` を明示し、要る関連はサービスの中で読み込んでから返す

## ロールバックと伝播

- 既定では、チェック例外を投げてもコミットされる。コミットさせる業務例外に頼っていないなら、Spring 6.2 以降は `@Configuration` の
  `@EnableTransactionManagement(rollbackOn = RollbackOn.ALL_EXCEPTIONS, proxyTargetClass = true)` で既定を変え、コミットさせたい例外だけ `noRollbackFor` で書く。
  6.1 以前は `rollbackFor = Exception.class` を付けるか、実行時例外に包んで投げ直す
- 伝播は、理由が無ければ既定の `REQUIRED` のまま使う。参加した内側の `@Transactional` が投げた、ロールバックの対象になる例外
  （既定なら実行時例外、上の設定ならチェック例外も）を、外側で握りつぶして続けない（コミットの時点で全体が巻き戻り、例外になる）
- `REQUIRES_NEW` は、外側の成否と独立に残すもの、失敗しても外側を巻き込みたくないもの、AFTER_COMMIT のリスナーでの書き込みだけに使う。接続を 2 本使うので接続プールを同時に走るスレッドの数より大きくし、外側と同じ行を更新しない
- 1 件ずつ独立に確定する繰り返しは、ループの側にトランザクションを付けず、1 件分を別の Bean の `@Transactional` のメソッドにする

## トランザクションと外部への副作用

- トランザクションの中で外部 API の呼び出し・メール・メッセージの送信をしない（待つ間ずっと接続とロックを握り、ロールバックしても戻らない）
- 外部の結果を DB に書くなら、トランザクションを持たないメソッドから「短いトランザクション → 外部の呼び出し → 短いトランザクション」の順に呼び、
  途中で落ちたときの回収の仕方も決める
- コミットの後に送るもののうち、失っても困らない通知やキャッシュの削除は `@TransactionalEventListener`（既定の AFTER_COMMIT）、
  確実に届けたいものは outbox（業務のデータと同じトランザクションで DB に書き、後で送る）にする。
  リスナーが終わるまで接続は返らないので、時間のかかる送信は別スレッドに渡す。outbox は同じものが 2 度届くことがあるので、受ける側は 2 度届いてもよいように作る
- AFTER_COMMIT のリスナーで DB に書くなら `@Transactional(propagation = Propagation.REQUIRES_NEW)` を付ける（無いと、エラーなしにコミットされない）
- `@TransactionalEventListener` は、トランザクションの外で発行したイベントを黙って捨てる。その経路でも動かすなら `fallbackExecution = true` を付ける

## テスト

- サービスクラスの単体テストでは Spring のコンテキストを起動しない（`@SpringBootTest` を使わない）。依存はコンストラクタに渡して `new` で組み立てる
- 純粋なロジックの依存（自作の計算クラスなど）はモックにせず、`new` で作った本物を渡す。代替するのはプロセス外の依存（DB・外部 API）だけで、
  代替の形は `rules/testing/testing.md`「2. モックは原則使わない」のとおりフェイクを優先する
- プロセス外の依存を Mockito のモックで代替するときは、戻り値のスタブ（`when(…).thenReturn(…)`）に留め、結果はサービスの戻り値・状態で確かめる。
  `verify` は戻り値で確かめられない副作用（通知の送信・削除の実行など）だけに使う
- Web 層・永続化層は、コンテキスト全体ではなくスライス（`@WebMvcTest`・`@DataJpaTest`）で確かめる
- コンテキスト全体を起動するテスト（`@SpringBootTest`）は、全体の結線と E2E の確認に限って数を絞る
- 本物の DB でしか確かめられない流れ（保存して読み戻すなど）だけを少数の統合テストに分け、インメモリの代替（H2 など）ではなく
  Testcontainers で本番と同じ DB を使う
- コンテナは static の `@Container` ではなく `@TestConfiguration` の Bean にし、接続は `@ServiceConnection` で渡す
- テスト用の Bean を足すには `@TestConfiguration` を使う（ネストした `@Configuration` は、足すのではなくアプリ本体の設定を置き換える）。
  時計のように固定の代替で足りるものは、モックではなくその `@Bean` で渡す
- `@SpringBootTest` のテストの構成（プロファイル・Bean の差し替え・コンテナ）は 1 つのメタアノテーションにまとめて共有する。
  クラスごとの `@MockitoBean`・プロパティの上書きは、その組み合わせの数だけ起動が増えるので少数にする
- テスト用の設定は差分だけを `application-test.yml` に書き、`@ActiveProfiles("test")` で有効にする。
  テストのリソースに本体と同じ名前の `application.yml` を置かない（本体の設定が丸ごと読まれなくなる）

## テストのトランザクション

- テストを `@Transactional` で包む（`@DataJpaTest` は既定で付く）と、境界で起きることが本番と変わる。JPA では `flush()` してから検証する
- 遅延ロード・コミット後のリスナー・`REQUIRES_NEW` の書き込みを確かめるテストは、トランザクションで包まない
  （`@DataJpaTest` なら `@Transactional(propagation = Propagation.NOT_SUPPORTED)` で外す）か、`TestTransaction` でコミットさせ、データを自分で片付ける
- `RANDOM_PORT` で起動したサーバーの書き込みは、テストの `@Transactional` ではロールバックされない。テストごとに一意なデータを使うか、明示的に消す

## JPA のエンティティ

- `@Entity` をそのままドメインとして使う単一モデルで始め、業務のルールはエンティティのメソッドに書く
- 次の兆候が出た集約だけ、ドメインから JPA を外す（純 Java のドメインモデルと JPA 用のクラスに分けるなど）
  - 不変条件のために `final` や不変の値オブジェクトを使いたいが、JPA の制約とぶつかる
  - テーブルの正規化や既存のスキーマの都合で、ドメインの形と大きくずれる
  - 遅延ロードの扱いがドメインのテストや利用側を汚している
