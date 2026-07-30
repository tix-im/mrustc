enum Expr {
    Unit,
    Async(ExprAsync),
}

struct ExprAsync;

struct ItemFn {
    block: Box<Block>,
    asyncness: Option<()>,
}

enum Item {
    Fn(ItemFn),
}

enum Stmt {
    Expr(Expr, Option<()>),
    Item(Item),
    Other,
}

struct Block {
    stmts: Vec<Stmt>,
}

fn expect_expr_ref(_: &Expr) {
}

fn find_expr(stmt: &Stmt) -> bool {
    if let Stmt::Expr(expr, _semi) = stmt {
        expect_expr_ref(expr);
        true
    }
    else {
        false
    }
}

fn find_expr_in_slice(stmts: &[Stmt]) -> Option<(&Stmt, &Expr)> {
    stmts.iter().rev().find_map(|stmt| {
        if let Stmt::Expr(expr, _semi) = stmt {
            Some((stmt, expr))
        }
        else {
            None
        }
    })
}

fn find_expr_in_block(block: &Block) -> Option<(&Stmt, &Expr)> {
    block.stmts.iter().rev().find_map(|stmt| {
        if let Stmt::Expr(expr, _semi) = stmt {
            Some((stmt, expr))
        }
        else {
            None
        }
    })
}

fn find_expr_from_item_fn(input: &ItemFn) -> Option<(&Stmt, &Expr)> {
    if input.asyncness.is_some() {
        return None;
    }

    let block = &input.block;

    let _inside_funs = block.stmts.iter().filter_map(|stmt| {
        if let Stmt::Item(Item::Fn(fun)) = stmt {
            if fun.asyncness.is_some() {
                return Some((stmt, fun));
            }
        }
        None
    });

    let (last_expr_stmt, last_expr) = block.stmts.iter().rev().find_map(|stmt| {
        if let Stmt::Expr(expr, _semi) = stmt {
            Some((stmt, expr))
        }
        else {
            None
        }
    })?;

    if let Expr::Async(_) = last_expr {
        return Some((last_expr_stmt, last_expr));
    }

    None
}

fn main() {
    let stmt = Stmt::Expr(Expr::Unit, None);
    assert!(find_expr(&stmt));
    assert!(find_expr_in_slice(&[stmt]).is_some());
    assert!(find_expr_in_block(&Block { stmts: vec![Stmt::Expr(Expr::Unit, None)] }).is_some());
    assert!(find_expr_from_item_fn(&ItemFn {
        block: Box::new(Block { stmts: vec![Stmt::Expr(Expr::Async(ExprAsync), None)] }),
        asyncness: None,
    }).is_some());
}
