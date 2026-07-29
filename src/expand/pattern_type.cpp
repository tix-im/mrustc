/*
 * MRustC - Rust Compiler
 * - pattern_type! compatibility for bootstrap targets
 */
#include <synext.hpp>
#include <ast/crate.hpp>
#include <ast/types.hpp>
#include "../parse/common.hpp"
#include "../parse/interpolated_fragment.hpp"
#include "../parse/parseerror.hpp"
#include "../parse/ttstream.hpp"

class CPatternTypeExpander:
    public ExpandProcMacro
{
    ::std::unique_ptr<TokenStream> expand(
        const Span& sp,
        const AST::Crate&,
        const TokenTree& tt,
        AST::Module&
        ) override
    {
        auto lex = TTStream(sp, ParseState(), tt);
        auto ty = Parse_Type(lex);

        Token tok;
        GET_CHECK_TOK(tok, lex, TOK_IDENT);
        if( tok.ident().name != "is" ) {
            throw ParseError::Unexpected(lex, tok);
        }
        if( LOOK_AHEAD(lex) == TOK_EOF ) {
            throw ParseError::Unexpected(lex, lex.getToken());
        }
        while( GET_TOK(tok, lex) != TOK_EOF ) {
            // The bootstrap compiler preserves the base representation and
            // leaves the pattern validity invariant to the resulting rustc.
        }

        auto fragment = InterpolatedFragment(mv$(ty));
        return box$( TTStreamO(
            sp,
            ParseState(),
            TokenTree(Token(Token::TagTakeIP(), mv$(fragment)))
            ) );
    }
};

STATIC_MACRO("pattern_type", CPatternTypeExpander);
