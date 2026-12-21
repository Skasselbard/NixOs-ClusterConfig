# Framework-managed network metadata shared by every network type.
#
# Network types own only their type-specific declaration/resolved payload;
# metadata such as tags, type, members and address grouping belongs to the
# framework so every network type participates consistently in selectors and
# resolved views.
{ lib }:

let

  mkOption = lib.mkOption;

  listOf = lib.types.listOf;
  str = lib.types.str;

  tagSetType = (listOf str) // {
    merge = loc: defs: lib.unique ((listOf str).merge loc defs);
  };

in
{
  declarationOptions = {
    tags = mkOption {
      description = "Framework-managed network tags used by destination selectors.";
      type = tagSetType;
      default = [ ];
    };
  };

  declarationFieldNames = [ "tags" ];
  resolvedFieldNames = [
    "type"
    "tags"
    "members"
    "addresses"
  ];
}
