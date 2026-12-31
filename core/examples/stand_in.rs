//! 시험이 공식 CLI 대신 실행하는 프로그램. 어느 운영체제에서나 같은 시험을 돌리려고 셸 스크립트 대신 쓴다.

use serde_json::{Value, json};
use std::fs::File;
use std::io::{Write, stdin, stdout};
use std::path::PathBuf;
use std::process::Command;
use std::time::Duration;

fn say(text: &str) {
    stdout().write_all(text.as_bytes()).and_then(|()| stdout().flush()).unwrap();
}

/// `ANSWERS`에 준비한 답을 요청마다 하나씩 돌려주고, 다 쓰면 끝난다. 없으면 `CODEX_HOME`의 로그인으로 답한다.
fn app_server() {
    let requests = stdin().lines().map(|line| serde_json::from_str::<Value>(&line.unwrap()).unwrap());
    let mut answers = std::env::var("ANSWERS").ok().map(|answers| {
        let answers: Vec<Value> = serde_json::from_str(&answers).unwrap();
        std::iter::once(json!({"result": {}})).chain(answers)
    });
    for request in requests.filter(|request| request.get("id").is_some()) {
        let answer = answers.as_mut().map_or_else(|| Some(answer_of_login(&request["method"])), Iterator::next);
        let Some(mut answer) = answer else { return };
        answer["id"] = request["id"].clone();
        say(&format!("{}\n{answer}\n", json!({"method": "note"})));
    }
}

/// 로그인 파일에 `renewed`가 있으면 만료된 토큰처럼 그 값으로 바꿔 적고 답한다.
fn answer_of_login(method: &Value) -> Value {
    let file = PathBuf::from(std::env::var("CODEX_HOME").unwrap()).join("auth.json");
    let mut login: Value = serde_json::from_str(&std::fs::read_to_string(&file).unwrap()).unwrap();
    if let Some(renewed) = login.get("renewed").cloned() {
        std::fs::write(&file, renewed.to_string()).unwrap();
        login = renewed;
    }
    match method.as_str().unwrap() {
        "account/read" => json!({"result": {"account": {"type": "chatgpt", "email": login["email"]}}}),
        "account/rateLimits/read" => json!({"result": {"accountId": login["workspace"]}}),
        _ => json!({"result": {}}),
    }
}

/// `ENDS`대로 끝나는 로그인. `never`는 끝나지 않고, `silent`는 링크도 주지 않는다.
fn end_login(ends: &str) -> ! {
    // 단계를 보는 쪽이 링크를 볼 틈을 준다.
    std::thread::sleep(Duration::from_millis(if ends == "never" { 60_000 } else { 400 }));
    std::process::exit(i32::from(ends == "badly"))
}

fn codex_login(ends: &str) -> ! {
    let mut requests = stdin().lines().map(|line| serde_json::from_str::<Value>(&line.unwrap()).unwrap());
    let mut next = |method: &str| requests.find(|request| request["method"] == method).unwrap()["id"].clone();
    say(&format!("{}\n", json!({"id": next("initialize"), "result": {}})));
    let id = next("account/login/start");
    if ends == "silent" {
        end_login("never")
    }
    let link = format!("https://auth.openai.com/oauth/authorize?folder={}", std::env::var("CODEX_HOME").unwrap());
    say(&format!("{}\n", json!({"id": id, "result": {"loginId": "1", "authUrl": link}})));
    if ends == "never" {
        end_login(ends)
    }
    std::thread::sleep(Duration::from_millis(400));
    say(&format!("{}\n", json!({"method": "account/login/completed", "params": {"success": ends == "well"}})));
    std::thread::sleep(Duration::from_secs(60));
    unreachable!()
}

/// `code`는 브라우저를 열지 못해 코드를 기다린다.
fn claude_login(ends: &str) -> ! {
    say("Opening browser\nIf the browser didn't open, visit:\nhttps://claude.ai/oauth/authorize?short\nPaste code > ");
    if ends == "code" {
        let mut code = String::new();
        stdin().read_line(&mut code).unwrap();
        std::process::exit(i32::from(code.trim_end_matches(['\r', '\n']) != "1234"))
    }
    if let Ok(browser) = std::env::var("BROWSER") {
        let link = format!(
            "https://claude.com/cai/oauth/authorize?folder={}&a=b",
            std::env::var("CLAUDE_CONFIG_DIR").unwrap()
        );
        assert!(Command::new(browser).arg(link).status().unwrap().success());
    }
    end_login(ends)
}

fn main() {
    if let Ok(ends) = std::env::var("ENDS") {
        match std::env::args().nth(1).as_deref() {
            Some("app-server") => codex_login(&ends),
            Some("auth") => claude_login(&ends),
            _ => {
                let link = "https://accounts.google.com/o/oauth2/auth?a=b";
                say(&format!("Opening your browser\n\n  {link}\n\nWaiting...\n"));
                // 맥에서는 PATH의 `open`이 브라우저를 연다.
                if cfg!(unix) {
                    assert!(Command::new("open").arg(link).status().unwrap().success());
                }
                end_login(&ends)
            }
        }
    }
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    let file = || File::create(&arguments[1]).unwrap();
    match arguments[0].as_str() {
        "app-server" => app_server(),
        "greet" => {
            let mut line = String::new();
            stdin().read_line(&mut line).unwrap();
            say(&format!("got {line}partial"));
        }
        // 자식을 띄우고 아무 말도 하지 않는다.
        "family" => {
            let mut child =
                Command::new(std::env::current_exe().unwrap()).args(["hold", &arguments[1]]).spawn().unwrap();
            child.wait().unwrap();
        }
        // 살아 있는 동안 파일을 잠근다.
        "hold" => {
            let file = file();
            file.lock().unwrap();
            std::thread::sleep(Duration::from_secs(60));
        }
        "endless" => loop {
            say(&"a".repeat(1_024));
        },
        other => panic!("{other}"),
    }
}
