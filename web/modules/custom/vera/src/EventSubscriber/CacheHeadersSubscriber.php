<?php

declare(strict_types=1);

namespace Drupal\vera\EventSubscriber;

use Drupal\Core\Config\ConfigFactoryInterface;
use Drupal\Core\Site\Settings;
use Symfony\Component\EventDispatcher\EventSubscriberInterface;
use Symfony\Component\HttpKernel\Event\ResponseEvent;
use Symfony\Component\HttpKernel\KernelEvents;

/**
 * Splits browser and shared cache TTLs on default-cached responses.
 *
 * Drupal core's FinishResponseSubscriber emits a single
 * "Cache-Control: public, max-age=N" header for cacheable pages, where N
 * is system.performance.cache.page.max_age. We override that value to 1
 * year (in settings.php when DRUPAL_VARNISH_HOST is set) so Varnish/CDN
 * caches deeply, but that long TTL also leaks into the browser and we
 * can't get fresh content to clients until the year is up.
 *
 * This subscriber rewrites that header so browsers revalidate quickly
 * while Varnish/CDN keep the long TTL — Varnish is invalidated via the
 * purge / varnish_purger modules when content changes.
 *
 * The rewrite only fires when the response's max-age is exactly the
 * configured page max_age (i.e. the default value core wrote). If another
 * controller, route, or module set its own TTL we leave it alone — they
 * picked that value for a reason.
 *
 * The browser TTL defaults to 60 seconds and can be overridden in
 * settings.php with $settings['vera.cache.browser_max_age'].
 */
final class CacheHeadersSubscriber implements EventSubscriberInterface {

  /**
   * Default browser-facing max-age in seconds.
   */
  private const int DEFAULT_BROWSER_MAX_AGE = 60;

  public function __construct(
    private readonly ConfigFactoryInterface $configFactory,
  ) {}

  /**
   * {@inheritdoc}
   */
  public static function getSubscribedEvents(): array {
    // FinishResponseSubscriber runs at priority 0; run after it so the
    // Cache-Control header is already in place when we rewrite it.
    return [
      KernelEvents::RESPONSE => ['onResponse', -1024],
    ];
  }

  /**
   * Rewrites Cache-Control to split browser and shared-cache TTLs.
   */
  public function onResponse(ResponseEvent $event): void {
    if (!$event->isMainRequest()) {
      return;
    }

    $headers = $event->getResponse()->headers;

    // Only touch responses Drupal already marked as publicly cacheable
    // with an explicit max-age. Anything else (private, no-cache,
    // uncacheable dynamic responses) is left untouched.
    if (!$headers->hasCacheControlDirective('public')) {
      return;
    }
    if (!$headers->hasCacheControlDirective('max-age')) {
      return;
    }

    $page_max_age = (int) $this->configFactory
      ->get('system.performance')
      ->get('cache.page.max_age');
    $shared_max_age = (int) $headers->getCacheControlDirective('max-age');

    // Only rewrite when the response is using the default page TTL — any
    // other value means a deliberate choice by someone else.
    if ($shared_max_age !== $page_max_age) {
      return;
    }

    $browser_max_age = (int) Settings::get('vera.cache.browser_max_age', self::DEFAULT_BROWSER_MAX_AGE);

    $headers->set(
      'Cache-Control',
      sprintf(
        'public, max-age=%d, s-maxage=%d, must-revalidate',
        $browser_max_age,
        $shared_max_age,
      ),
    );
  }

}
