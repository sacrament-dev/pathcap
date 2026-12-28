# pathcap

[English](README.md)

pathcapは、Linuxのホストとコンテナの間をパケットがどう通ったかを記録し、1つのファイルに保存するツールです。
保存したファイルを[Pcaparium](https://pcaparium.sacrament.dev/paths)で開くと、パケットごとの通り道が図になります。
コンテナにつながらないとき、パケットがどこまで届いたかを調べられます。

![Pcapariumの画面。ホストの下にclient、web、api、dbの4つのコンテナが並び、1つのパケットがclientからホストを通ってwebに届くまでを線で示している。](docs/pcaparium.png)

Docker、Docker Compose、Podmanに対応しています。
Kubernetesでは、同じノードで動いているPodを記録できます。
パケットの記録には[retis](https://github.com/retis-org/retis)を使います。
CiliumのようにBPFプログラムがパケットを処理している環境では、[bpf-ninja](https://github.com/takehaya/bpf-ninja)も使います。
pathcapはこの2つを起動し、記録したパケットがどのコンテナのものかを、コンテナの名前で示します。

> [!WARNING]
> - 実行にはroot権限が必要です。
> - 記録している間は、ホスト全体の通信が遅くなります。[記録中の負荷](#記録中の負荷)と[ホストへの影響](#ホストへの影響)を先に読んでください。
> - ファイルには、パケットの中身がそのまま入ります。暗号化されていないパスワードも含まれます。コンテナの名前や、カーネルのメモリのアドレスも入ります。公開しないでください。

## インストール

pathcapは1つのBashスクリプトです。
rootで実行するものなので、ダウンロードしたらチェックサムを照合し、中身を読んでから入れてください。

```bash
curl -fLO https://github.com/sacrament-dev/pathcap/releases/latest/download/pathcap
curl -fLO https://github.com/sacrament-dev/pathcap/releases/latest/download/pathcap.sha256
sha256sum -c pathcap.sha256
less pathcap
sudo install -m 755 pathcap /usr/local/bin/pathcap
```

RHELなどで`sudo pathcap`が見つからないときは、`sudo /usr/local/bin/pathcap`と書きます。
使わなくなったら、このファイルを消します。
retisのイメージは`docker rmi quay.io/retis/retis`で消せます。

コンテナが動いているホストで、次のものを使います。
必ず要るのは、初めの2つです。

- 現行のディストリビューションのLinuxが必要です。カーネルのBTF（`/sys/kernel/btf/vmlinux`）とkprobesを使います。Docker Desktopはコンテナを仮想マシンの中で動かすため、使えません。
- retisが必要です。DockerかPodmanがあれば、インストールしなくても構いません。どのコマンドにも`--retis-image quay.io/retis/retis`を付けると、pathcapがretisのコンテナイメージを使います。[Fedora、RHEL、CentOS Stream向けのパッケージ](https://retis.readthedocs.io/en/stable/install/)もあります。
- CiliumのようにXDPやtcのプログラムがパケットを処理している場合に限り、bpf-ninja 0.36以降と`bpftool`も必要です。
- PerlかPython 3を使います。ほとんどのホストには初めから入っています。どちらもないと、記録中にコンテナが入れ替わったときに名前を取り違えることがあります。

次のコマンドは、何も記録せずに、足りないものを表示します。

```bash
sudo pathcap check --retis-image quay.io/retis/retis
```

`Ready to record`と表示されれば、記録できます。
bpf-ninjaやbpftoolがないという表示は、XDPやtcのプログラムを使っていなければ無視して構いません。

## 初めての記録

練習用のコンテナを起動します。

```bash
docker run -d --name web -p 8080:80 nginx:alpine
```

ポート8080の記録を始めます。
初回はretisのイメージをダウンロードするので、始まるまでに時間がかかります。

```console
$ sudo pathcap --port 8080 --retis-image quay.io/retis/retis
  Behind port 8080 is web, 172.17.0.2 port 80
Starting. This can take some seconds...
Recording: port 8080 or (host 172.17.0.2 and port 80)
Now make the traffic. Then press Ctrl-C. (It also stops at 100.0 MB.)
```

`Now make the traffic`と表示されたら、別のターミナルで次のコマンドを実行します。

```bash
curl http://172.17.0.1:8080/
```

`172.17.0.1`は、Dockerの標準のネットワークでホストに付いているアドレスです。
`localhost`を使うと、Dockerの中継用のプロセスがいったん接続を受け、コンテナへは別の接続を作ります。

元のターミナルに戻り、Ctrl-Cを押して記録を終えます。

```console
Saving...
Saved /home/you/pathcap-20261228-193000.tar.gz (8 KB)
How often packets were recorded, and where. Each packet counts several times:
      90  this computer
      43  web
Open it at https://pcaparium.sacrament.dev/paths
The page reads it in your browser, and nothing is uploaded. But the file holds the
contents of packets, so don't pass it on carelessly.
```

数字は、ホストとコンテナのそれぞれで記録した回数です。
`this computer`がホストを指します。
1つのパケットを複数の場所で記録するので、パケットの数より多くなります。

記録ファイルは、pathcapを実行したディレクトリにできます。
ブラウザが別のPCにあるなら、`scp`などでそのPCにコピーします。
[Pcapariumのページ](https://pcaparium.sacrament.dev/paths)を開き、`Open a recording`を押して、記録ファイルを選びます。
表のパケットを選ぶと、通り道が線で表示されます。

練習が終わったら、`docker rm -f web`でコンテナを消します。

## 記録の対象

retisをインストールしていなければ、どのコマンドにも`--retis-image quay.io/retis/retis`を付けます。

| 記録したいもの                          | オプション             |
| --------------------------------------- | ---------------------- |
| ポートと、その転送先のコンテナ          | `--port 8080`          |
| 複数のポート                            | `--port 8080,5000`     |
| コンテナ、またはComposeのサービス全体   | `--container web`      |
| 複数のコンテナ                          | `--container web,api`  |
| このノードにあるKubernetesのPodか、そのService | `--container shop/web` |
| KubernetesのServiceのNodePort           | `--port 30456`         |
| IPアドレス                              | `--host 192.0.2.7`     |
| すべての通信                            | `--all`                |

`shop/web`は、名前空間`shop`にある`web`というPodかServiceを指します。
ポートに加えてコンテナかIPアドレスも指定すると、ポートと相手の両方の条件に当てはまるパケットだけを記録します。
`--for 30s`を加えると、30秒後に自動で止まります。
すべてのオプションは`pathcap --help`で確認できます。

`--dry-run`を付けると、実行するコマンドを表示するだけで終わります。
root権限なしでDockerを使える環境なら、`--dry-run`もroot権限なしで使えます。
ただし、bpf-ninjaのコマンドはrootで実行したときだけ表示します。

## ホストへの影響

- pathcapは、コンテナやPodの名前を調べるため、Docker、Podman、`ip netns`に問い合わせ、プロセス名も読みます。Kubernetesのノードでは`crictl`にも問い合わせます。kindのノードでは、`docker exec`で`crictl`を実行します。すでにあるコンテナを起動、停止、変更することはありません。
- Kubernetesのノードで`--port`か`--container`を指定するか、`check`を実行すると、`kubectl get`でクラスターのServiceとEndpointSliceも読みます。このとき、実行した人のkubeconfigか`/etc/kubernetes/admin.conf`を使います。`--names docker`を付けると、Kubernetesには問い合わせません。
- retisとbpf-ninjaは、パケットを観察するだけのBPFプログラムをカーネルに読み込みます。このBPFプログラムは、pathcapが終わるとカーネルから消えます。`kill -9`で強制終了した場合も同じです。
- ファイアウォールの設定は変えません。`--nft`を付けた場合に限り、パケットに適用されたルールを調べるため、記録中だけnftablesにテーブルを1つ追加します。
- `--retis-image`を付けると、DockerかPodmanがイメージをダウンロードし、ホストのrootに近い権限で動かします。与える権限は`--dry-run`で確認できます。重要なサーバーでは、`--retis-image quay.io/retis/retis@sha256:...`のように、イメージをダイジェストで指定してください。
- 記録中のデータは、`/var/tmp`の中の、rootしか読めないディレクトリに置きます。記録ファイルの所有者は実行した人になり、ほかの人は読めません。rootしか書き込めない場所に保存したときは、所有者もrootになります。すでにあるファイルを上書きすることはありません。
- `kill -9`で強制終了したときや、記録ファイルを保存できなかったときは、パケットの中身が入ったディレクトリが`/var/tmp`に残ります。次に実行したときに、消し方を表示します。
- pathcapが外部にデータを送ることはありません。Pcapariumも、ファイルをアップロードせずにブラウザの中で読みます。
- `--retis`と`--bpf-ninja`に指定したプログラムは、rootで動きます。そのため、sudoの設定でpathcapだけを許可しても、すべてを許可したのと同じになります。

## 記録中の負荷

記録中は、対象にしていない通信も含めて、ホストを通るすべてのパケットの処理に時間がかかります。
CPUが2つの小さなサーバーで、コンテナ間で300 MBを転送して測りました。
普段は0.09秒で終わる転送に、記録中は0.7秒から1.4秒かかりました。
8倍から15倍の時間ですが、速度は毎秒1.5 Gbitを上回っています。
通信の多いサーバーでは、`--for 10s`のように時間を短く区切って記録してください。

記録が始まるまでに3秒から10秒かかります。
記録が100 MBに達すると、自動で止まります。
上限は`--max-size`で変えられますが、Pcapariumで開けるのは400 MBまでです。
通信が多すぎてretisが記録しきれなかった場合は、記録できなかった件数を表示します。

## 制限

- 記録できるのは、pathcapを実行したホストを通るパケットだけです。クラスターのほかのノードを通るパケットは記録できません。
- tail callだけで実行されるBPFプログラムは記録しません。同時に記録できるBPFプログラムは16個までです。
- すぐに終わるコンテナは、どのパケットがそのコンテナのものか分からないことがあります。複数のコンテナが同時に起動したときに起こりやすく、その場合は該当するコンテナの名前を表示します。
- コンテナが別のIPアドレスで再起動すると、その後の通信は記録しません。その場合は、該当するコンテナの名前を表示します。
- rootlessのDockerとPodmanのコンテナは見つけられません。

次の環境で動作を確かめました。

- x86-64のUbuntu 22.04と24.04で、カーネルは6.8と7.0です。
- コンテナの実行環境は、Docker 28と29、Podman 3.4と4.9です。
- Kubernetesは、kindで作った3ノードのクラスターを使いました。

ほかのディストリビューションのコマンドでスクリプトが動くことも、Ubuntuのカーネルの上のコンテナで確かめました。
試したのは、Debian 12と13、Ubuntu 20.04、AlmaLinux 8と9、Fedora 43、openSUSE Leap 15.6、Amazon Linux 2023、Arch Linuxです。

ほかのディストリビューションのカーネル、Arm、Kubernetesのほかのコンテナランタイムやネットワークプラグインでは、動作を確かめていません。

## 問題の報告

[GitHubのIssue](https://github.com/sacrament-dev/pathcap/issues/new/choose)に、日本語か英語で書いてください。
`sudo pathcap check`の出力があると、原因を調べやすくなります。
`--retis-image`を付けて記録したなら、`check`にも同じものを付けてください。
実際のネットワークで記録したファイルは添付しないでください。

セキュリティの問題は、公開のIssueには書かず、[SECURITY.md](SECURITY.md)の方法で報告してください。

## 開発

```
pathcap        入り口
lib            本体。読み込む順に番号が付いている
lib/names      名前の調べ方。新しい環境に対応するときは、ここにファイルを追加する
docs           記録ファイルの形式
tests          batsのテスト。retisの代わりになるスクリプトを使う
lab            本物のカーネル、Docker、retis、bpf-ninjaを使った記録のテスト
scripts        pathcapを1つのファイルにまとめ、リリースするファイルを作る
```

```bash
./pathcap --help        # 1つのファイルにまとめなくても動く
shellcheck pathcap lib/*.sh lib/names/*.sh scripts/*
scripts/install-cccc    # 読みにくい関数を見つけるccccを入れる
cccc .
sudo bats tests
```

記録ファイルの形式は[docs/format.md](docs/format.md)、`lab`の使い方は[lab/README.md](lab/README.md)にあります。
どちらも英語で書いています。

## ライセンス

[Apache License 2.0](LICENSE)で公開しています。
retisとbpf-ninjaは別のプログラムで、それぞれのライセンスに従います。pathcapには含まれていません。
