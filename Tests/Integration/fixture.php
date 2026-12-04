<?php
// Executed only by the disposable DDEV fixture runner.
$url = $args[0];
update_option('dockyard_serialised', ['url' => $url . '/content', 'nested' => ['link' => $url . '/nested']]);
$post = wp_insert_post(['post_title' => 'Dockyard integration', 'post_status' => 'publish']);
update_post_meta($post, 'field_link', ['url' => $url . '/acf', 'title' => 'Fixture']);
update_post_meta($post, '_field_link', 'field_dockyard_fixture');

global $wpdb;
$wpdb->query('CREATE TABLE dockyard_outside_prefix (content VARCHAR(250))');
$wpdb->insert('dockyard_outside_prefix', ['content' => $url . '/preserved']);
$wpdb->query("UPDATE `{$wpdb->posts}` SET guid = 'https://fixture.invalid/guid' WHERE ID = " . (int) $post);
