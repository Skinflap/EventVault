@tool
extends EditorPlugin
## Registers the EventVault autoload when the plugin is enabled in the editor.

const AUTOLOAD_NAME := "EventVault"

func _enter_tree() -> void:
	add_autoload_singleton(AUTOLOAD_NAME, "res://addons/event_vault/event_vault.gd")

func _exit_tree() -> void:
	remove_autoload_singleton(AUTOLOAD_NAME)
