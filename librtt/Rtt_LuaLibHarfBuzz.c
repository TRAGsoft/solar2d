//////////////////////////////////////////////////////////////////////////////
//
// This file is part of the Solar2D game engine.
// For overview and more information on licensing please refer to README.md
// Home page: https://github.com/coronalabs/corona
// Contact: support@Solar2D.com
//
//////////////////////////////////////////////////////////////////////////////

#include "lua.h"
#include "lauxlib.h"
#include "../external/harfbuzz/src/hb.h"
#include "../external/harfbuzz/src/hb-ot.h"
#include <limits.h>
#include <float.h>
#include <string.h>

static const char kFontType[] = "harfbuzz.font";

static int
DestroyFont( lua_State *L )
{
	hb_font_t **font = (hb_font_t **)luaL_checkudata( L, 1, kFontType );
	hb_font_destroy( *font );
	*font = NULL;
	return 0;
}

static int
NewFont( lua_State *L )
{
	size_t length;
	const char *data = luaL_checklstring( L, 1, &length );
	luaL_argcheck( L, length <= UINT_MAX, 1, "font data is too large" );

	hb_font_t **font = (hb_font_t **)lua_newuserdata( L, sizeof( hb_font_t * ) );
	*font = NULL;
	luaL_getmetatable( L, kFontType );
	lua_setmetatable( L, -2 );

	hb_blob_t *blob = hb_blob_create( data, (unsigned)length, HB_MEMORY_MODE_DUPLICATE, NULL, NULL );
	hb_face_t *face = hb_face_create( blob, 0 );
	hb_blob_destroy( blob );
	if ( hb_face_get_glyph_count( face ) == 0 )
	{
		hb_face_destroy( face );
		return luaL_argerror( L, 1, "invalid OpenType font data" );
	}

	*font = hb_font_create( face );
	hb_face_destroy( face );
	hb_ot_font_set_funcs( *font );
	return 1;
}

static hb_font_t *
CheckFont( lua_State *L )
{
	hb_font_t *font = *(hb_font_t **)luaL_checkudata( L, 1, kFontType );
	luaL_argcheck( L, font != NULL, 1, "font has been released" );
	return font;
}

static int
GetUnitsPerEm( lua_State *L )
{
	lua_pushinteger( L, hb_face_get_upem( hb_font_get_face( CheckFont( L ) ) ) );
	return 1;
}

static int
GetNominalGlyph( lua_State *L )
{
	hb_font_t *font = CheckFont( L );
	lua_Number cp = luaL_checknumber( L, 2 );
	luaL_argcheck( L, cp >= 0 && cp <= 0x10FFFF && cp == (unsigned)cp &&
		( cp < 0xD800 || cp > 0xDFFF ), 2, "expected a Unicode scalar value" );
	hb_codepoint_t glyph;
	if ( ! hb_font_get_nominal_glyph( font, (hb_codepoint_t)cp, &glyph ) )
	{
		lua_pushnil( L );
	}
	else
	{
		lua_pushinteger( L, glyph );
	}
	return 1;
}

static int
GetGlyphExtents( lua_State *L )
{
	hb_font_t *font = CheckFont( L );
	lua_Number glyph = luaL_checknumber( L, 2 );
	luaL_argcheck( L, glyph >= 0 && glyph <= UINT_MAX && glyph == (unsigned)glyph,
		2, "expected an unsigned glyph ID" );
	hb_glyph_extents_t bounds;
	if ( glyph >= hb_face_get_glyph_count( hb_font_get_face( font ) ) ||
		! hb_font_get_glyph_extents( font, (hb_codepoint_t)glyph, &bounds ) )
	{
		lua_pushnil( L );
		return 1;
	}
	lua_pushinteger( L, bounds.x_bearing );
	lua_pushinteger( L, bounds.y_bearing );
	lua_pushinteger( L, bounds.width );
	lua_pushinteger( L, bounds.height );
	return 4;
}

static int
GetHorizontalExtents( lua_State *L )
{
	hb_font_extents_t metrics;
	if ( ! hb_font_get_h_extents( CheckFont( L ), &metrics ) )
	{
		lua_pushnil( L );
		return 1;
	}
	lua_pushinteger( L, metrics.ascender );
	lua_pushinteger( L, metrics.descender );
	lua_pushinteger( L, metrics.line_gap );
	return 3;
}

static int
PushGlyphs( lua_State *L )
{
	hb_buffer_t *buffer = (hb_buffer_t *)lua_touserdata( L, 1 );
	unsigned count;
	const hb_glyph_info_t *glyphs = hb_buffer_get_glyph_infos( buffer, &count );
	const lua_Number scale = lua_tonumber( L, 2 );
	const hb_glyph_position_t *positions = scale ? hb_buffer_get_glyph_positions( buffer, NULL ) : NULL;
	lua_createtable( L, (int)count, 0 );
	for ( unsigned i = 0; i < count; i++ )
	{
		lua_createtable( L, positions ? 6 : 2, 0 );
		lua_pushinteger( L, glyphs[i].codepoint );
		lua_rawseti( L, -2, 1 );
		lua_pushinteger( L, glyphs[i].cluster );
		lua_rawseti( L, -2, 2 );
		if ( positions )
		{
			const hb_glyph_position_t *p = &positions[i];
			lua_pushnumber( L, p->x_advance * scale ); lua_rawseti( L, -2, 3 );
			lua_pushnumber( L, p->y_advance * scale ); lua_rawseti( L, -2, 4 );
			lua_pushnumber( L, p->x_offset * scale ); lua_rawseti( L, -2, 5 );
			lua_pushnumber( L, p->y_offset * scale ); lua_rawseti( L, -2, 6 );
		}
		lua_rawseti( L, -2, (int)i + 1 );
	}
	return 1;
}

static int
Shape( lua_State *L )
{
	hb_font_t *font = CheckFont( L );
	size_t length;
	const char *text = luaL_checklstring( L, 2, &length );
	luaL_argcheck( L, length <= INT_MAX, 2, "text is too large" );
	const char *script = luaL_optstring( L, 3, NULL );
	const char *direction = luaL_optstring( L, 4, NULL );
	const char *language = luaL_optstring( L, 5, NULL );
	if ( script )
	{
		luaL_argcheck( L, strlen( script ) == 4, 3, "expected a four-letter script tag" );
	}
	if ( direction )
	{
		luaL_argcheck( L, strcmp( direction, "ltr" ) == 0 || strcmp( direction, "rtl" ) == 0 ||
			strcmp( direction, "ttb" ) == 0 || strcmp( direction, "btt" ) == 0, 4, "invalid direction" );
	}

	lua_Number scale = 0;
	if ( ! lua_isnoneornil( L, 6 ) )
	{
		lua_Number emSize = luaL_checknumber( L, 6 );
		luaL_argcheck( L, emSize > 0 && emSize <= DBL_MAX, 6, "expected a positive finite em size" );
		scale = emSize / hb_face_get_upem( hb_font_get_face( font ) );
	}
	lua_pushcfunction( L, PushGlyphs );
	hb_buffer_t *buffer = hb_buffer_create();
	hb_buffer_add_utf8( buffer, text, (int)length, 0, (int)length );
	if ( script ) { hb_buffer_set_script( buffer, hb_script_from_string( script, -1 ) ); }
	if ( direction ) { hb_buffer_set_direction( buffer, hb_direction_from_string( direction, -1 ) ); }
	if ( language ) { hb_buffer_set_language( buffer, hb_language_from_string( language, -1 ) ); }
	hb_buffer_guess_segment_properties( buffer );
	// Join controls participate in shaping but have no glyph to draw.
	hb_buffer_set_flags( buffer, HB_BUFFER_FLAG_REMOVE_DEFAULT_IGNORABLES );
	hb_shape( font, buffer, NULL, 0 );
	if ( !hb_buffer_allocation_successful( buffer ) )
	{
		hb_buffer_destroy( buffer );
		return luaL_error( L, "could not allocate shaping buffer" );
	}

	// Allocating Lua tables can run finalizers (including another shape call) or raise an error.
	// Keep this call's buffer alive until its result has been copied in either case.
	lua_pushlightuserdata( L, buffer );
	lua_pushnumber( L, scale );
	int status = lua_pcall( L, 2, 1, 0 );
	hb_buffer_destroy( buffer );
	if ( status != 0 )
	{
		return lua_error( L );
	}
	return 1;
}

int
luaopen_harfbuzz( lua_State *L )
{
	if ( luaL_newmetatable( L, kFontType ) )
	{
		lua_pushcfunction( L, DestroyFont );
		lua_setfield( L, -2, "__gc" );
		lua_pushstring( L, kFontType );
		lua_setfield( L, -2, "__metatable" );
		const luaL_Reg methods[] = {
			{ "shape", Shape },
			{ "getUnitsPerEm", GetUnitsPerEm },
			{ "getNominalGlyph", GetNominalGlyph },
			{ "getGlyphExtents", GetGlyphExtents },
			{ "getHorizontalExtents", GetHorizontalExtents },
			{ NULL, NULL }
		};
		lua_newtable( L );
		luaL_register( L, NULL, methods );
		lua_setfield( L, -2, "__index" );
	}
	lua_pop( L, 1 );
	lua_newtable( L );
	lua_pushcfunction( L, NewFont );
	lua_setfield( L, -2, "newFont" );
	return 1;
}
