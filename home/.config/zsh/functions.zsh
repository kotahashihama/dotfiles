# GitHub に private のリポジトリを作り、ghq の置き場へ SSH で取ってくる
function create-project() {
  local owner=$(gh api user -q .login) || return
  gh repo create "$1" --private && ghq get -p "$owner/$1"
}

# GitHub のリポジトリと、手元の作業ツリーを消す
function delete-project() {
  local owner=$(gh api user -q .login) || return
  # 名前の部分一致で探すと、名前を含む別のリポジトリまで消える
  local dir=$(ghq list --full-path --exact "$owner/$1")

  print -n "本当にリポジトリを削除してよろしいですか？ (Y/n) "
  local confirm
  read -r confirm

  if [[ -z $confirm || $confirm == [Yy] ]]; then
    gh repo delete "$owner/$1" --yes || return
    [[ -n $dir ]] && command rm -rf -- "$dir"
    print "Repository deleted successfully"
  else
    print "Deletion cancelled"
  fi
}

# 作業ディレクトリから上へ .clauth-profile を探し、見つかればそのアカウントで claude を起動する
# 見つからなければ、いつもの claude（グローバルのアカウント）で起動する
claude() {
  # アカウントを使わないコマンドまで通すと、そのたびに clauth が実行環境を作り、トークンを Keychain へ書く
  case ${1-} in
    -v | --version | -h | --help | update | upgrade | install | doctor)
      command claude "$@"
      return
      ;;
  esac

  local dir=$PWD profile
  while :; do
    if [[ -f $dir/.clauth-profile ]]; then
      profile=$(head -n 1 -- "$dir/.clauth-profile" | tr -d '[:space:]')
      break
    fi
    [[ $dir == / ]] && break
    dir=${dir:h}
  done
  if [[ -n $profile ]]; then
    command clauth start "$profile" "$@"
  else
    command claude "$@"
  fi
}
